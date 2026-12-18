defmodule Jido.Persistence.Ecto.AgentState do
  @moduledoc false

  # SQL stores ordinary values once. The private shape retains original keys and
  # types, so no atom is ever created from the database's JSON object names.
  @opaque_value %{"$jido" => "opaque"}
  @max_integer 9_007_199_254_740_991

  @spec dump(map()) :: {map(), term()}
  def dump(state) when is_map(state), do: split(state)

  @spec load(term(), term()) :: {:ok, map()} | {:error, :invalid_persistence_record}
  def load(state, shape) do
    with {:ok, result} when is_map(result) <- restore(state, shape),
         true <- dump(result) == {state, shape} do
      {:ok, result}
    else
      _ -> {:error, :invalid_persistence_record}
    end
  end

  @spec text?(binary()) :: boolean()
  def text?(value), do: String.valid?(value) and not String.contains?(value, <<0>>)

  defp split(nil), do: {nil, :null}
  defp split(value) when is_boolean(value), do: {value, :boolean}
  defp split(value) when is_integer(value) and abs(value) <= @max_integer, do: {value, :integer}
  defp split(value) when is_float(value) and abs(value) <= @max_integer and value !== -0.0, do: {value, :float}
  defp split(value) when is_binary(value), do: if(text?(value), do: {value, :string}, else: keep(value))

  defp split(value) when is_atom(value) do
    name = Atom.to_string(value)
    if text?(name), do: {name, {:atom, value}}, else: keep(value)
  end

  defp split(value) when is_list(value) do
    if List.improper?(value), do: keep(value), else: value |> Enum.map(&split/1) |> Enum.unzip()
  end

  defp split(value) when is_map(value) and not is_map_key(value, :__struct__) do
    Enum.reduce_while(value, {%{}, %{}}, fn {key, item}, {json, types} ->
      name = key_name(key)

      if is_binary(name) and text?(name) and not Map.has_key?(json, name) do
        {encoded, type} = split(item)
        {:cont, {Map.put(json, name, encoded), Map.put(types, key, type)}}
      else
        # A map with both :id and "id" cannot share a single JSON key.
        {:halt, keep(value)}
      end
    end)
  end

  defp split(value), do: keep(value)
  defp keep(value), do: {@opaque_value, {:term, value}}
  defp key_name(key) when is_atom(key), do: Atom.to_string(key)
  defp key_name(key) when is_binary(key), do: key
  defp key_name(_), do: nil

  defp restore(nil, :null), do: {:ok, nil}
  defp restore(value, :boolean) when is_boolean(value), do: {:ok, value}
  defp restore(value, :integer) when is_integer(value) and abs(value) <= @max_integer, do: {:ok, value}
  defp restore(value, :float) when is_number(value) and abs(value) <= @max_integer, do: {:ok, value * 1.0}
  defp restore(value, :string) when is_binary(value), do: if(text?(value), do: {:ok, value}, else: :error)

  defp restore(name, {:atom, atom}) when is_atom(atom) do
    if Atom.to_string(atom) == name, do: {:ok, atom}, else: :error
  end

  defp restore(@opaque_value, {:term, value}), do: {:ok, value}

  defp restore(values, types) when is_list(values) and is_list(types) do
    Enum.zip(values, types)
    |> Enum.reduce_while({:ok, []}, fn {value, type}, {:ok, items} ->
      case restore(value, type) do
        {:ok, item} -> {:cont, {:ok, [item | items]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, items} -> {:ok, Enum.reverse(items)}
      :error -> :error
    end
  end

  defp restore(json, types) when is_map(json) and is_map(types) and not is_map_key(types, :__struct__) do
    Enum.reduce_while(types, {:ok, %{}}, fn {key, type}, {:ok, result} ->
      with {:ok, value} <- Map.fetch(json, key_name(key)),
           {:ok, original} <- restore(value, type) do
        {:cont, {:ok, Map.put(result, key, original)}}
      else
        _ -> {:halt, :error}
      end
    end)
  end

  defp restore(_, _), do: :error
end
