defmodule Jido.Thread.Document do
  @moduledoc false

  @spec aliases([atom()]) :: %{optional(atom() | String.t()) => atom()}
  def aliases(fields) do
    Map.new(for key <- fields, name <- [key, Atom.to_string(key)], do: {name, key})
  end

  @spec normalize_fields(map(), %{optional(term()) => atom()}) :: {:ok, %{optional(atom()) => term()}} | :error
  def normalize_fields(map, aliases) do
    Enum.reduce_while(Map.to_list(map), {:ok, %{}}, fn {name, value}, {:ok, fields} ->
      with {:ok, key} <- Map.fetch(aliases, name),
           :ok <- check_collision(fields, key, value) do
        {:cont, {:ok, Map.put(fields, key, value)}}
      else
        _ -> {:halt, :error}
      end
    end)
  end

  @spec fetch_field(map(), atom()) :: {:ok, term()} | :error
  def fetch_field(map, key) when is_map(map) and is_atom(key) do
    case {Map.fetch(map, key), Map.fetch(map, Atom.to_string(key))} do
      {{:ok, value}, {:ok, other}} when value === other -> {:ok, value}
      {{:ok, _value}, {:ok, _other}} -> :error
      {{:ok, value}, :error} -> {:ok, value}
      {:error, {:ok, value}} -> {:ok, value}
      {:error, :error} -> {:ok, nil}
    end
  end

  @spec extract_fields(map(), [atom()]) :: {:ok, %{optional(atom()) => term()}} | :error
  def extract_fields(map, keys) when is_map(map) and is_list(keys) do
    Enum.reduce_while(keys, {:ok, %{}}, fn key, {:ok, fields} ->
      case fetch_field(map, key) do
        {:ok, value} -> {:cont, {:ok, Map.put(fields, key, value)}}
        :error -> {:halt, :error}
      end
    end)
  end

  @spec default(value, fallback) :: value | fallback when value: term(), fallback: term()
  def default(nil, fallback), do: fallback
  def default(value, _fallback), do: value

  defp check_collision(fields, key, value) do
    case Map.fetch(fields, key) do
      :error -> :ok
      {:ok, existing} when existing === value -> :ok
      {:ok, _existing} -> :error
    end
  end
end
