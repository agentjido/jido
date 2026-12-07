defmodule Jido.Flow.Defaults do
  alias Jido.Joi
  @moduledoc false

  alias Jido.Error

  @doc false
  @spec normalize(term(), module()) ::
          {:ok, map()} | {:error, Error.ValidationError.t()}
  def normalize(defaults, target) do
    with :ok <- map(defaults),
         {:ok, fields} <- flow_fields(target) do
      normalize_fields(defaults, fields)
    end
  end

  @doc false
  @spec encode(term(), module()) ::
          {:ok, map()} | {:error, Error.ValidationError.t()}
  def encode(defaults, target) do
    with :ok <- map(defaults),
         {:ok, fields} <- flow_fields(target),
         {:ok, defaults} <- normalize_fields(defaults, fields),
         {:ok, encoded} <- json(defaults, []),
         {:ok, decoded} <- decode_fields(encoded, fields),
         :ok <- check_round_trip(defaults, decoded, []) do
      {:ok, encoded}
    end
  end

  @doc false
  @spec decode(term(), module()) ::
          {:ok, map()} | {:error, Error.ValidationError.t()}
  def decode(defaults, target) do
    with :ok <- map(defaults),
         {:ok, fields} <- flow_fields(target) do
      decode_fields(defaults, fields)
    end
  end

  defp map(value) when is_map(value) and not is_struct(value), do: :ok
  defp map(_value), do: failure(:invalid_defaults, [], "Flow defaults must be a map")

  defp flow_schema(target) when is_atom(target) and target not in [nil, true, false] do
    case Jido.Instruction.resolve(target) do
      {:ok, %{kind: :flow}} -> {:ok, target.schema()}
      _other -> failure(:invalid_target, [], "Flow defaults require a Flow module")
    end
  rescue
    _error -> failure(:invalid_target, [], "Flow defaults require a Flow module")
  catch
    _kind, _reason -> failure(:invalid_target, [], "Flow defaults require a Flow module")
  end

  defp flow_schema(_target),
    do: failure(:invalid_target, [], "Flow defaults require a Flow module")

  defp flow_fields(target) do
    with {:ok, schema} <- flow_schema(target),
         do: schema_fields(schema)
  end

  defp schema_fields(schema) do
    case {Joi.Schema.kind(schema), Joi.Schema.fields(schema)} do
      {:map, {:ok, fields}} when is_list(fields) and fields != [] -> index_fields(fields)
      {:map, {:ok, fields}} when fields in [nil, []] -> {:ok, :open}
      _ -> failure(:invalid_schema, [], "Flow defaults require an object input schema")
    end
  end

  defp index_fields(fields) do
    names = Map.new(fields, fn {key, schema} -> {to_string(key), {key, schema}} end)

    if map_size(names) == length(fields) do
      {:ok, names}
    else
      failure(
        :ambiguous_schema,
        [],
        "Flow input schema contains ambiguous field names"
      )
    end
  end

  defp normalize_fields(defaults, fields) do
    with {:ok, defaults} <- collect_fields(defaults, fields),
         :ok <- portable(defaults, []) do
      {:ok, defaults}
    end
  end

  defp collect_fields(defaults, :open), do: {:ok, defaults}

  defp collect_fields(defaults, fields),
    do: Enum.reduce_while(defaults, {:ok, %{}}, &normalize_field(&1, &2, fields))

  defp normalize_field({key, value}, {:ok, normalized}, fields) do
    name = if is_atom(key) or is_binary(key), do: to_string(key)

    with true <- not is_nil(name),
         {:ok, {canonical, schema}} <- Map.fetch(fields, name),
         false <- Map.has_key?(normalized, canonical),
         {:ok, value} <- parse(schema, value, [canonical]) do
      {:cont, {:ok, Map.put(normalized, canonical, value)}}
    else
      false when is_nil(name) ->
        {:halt, failure(:invalid_field, [field_path(key)], "Flow default field is invalid")}

      :error ->
        {:halt, failure(:unknown_field, [field_path(key)], "Flow default field is unknown")}

      true ->
        {:halt, failure(:duplicate_field, [name], "Flow default field is present more than once")}

      {:error, _error} = error ->
        {:halt, error}
    end
  end

  defp decode_fields(defaults, :open), do: normalize_fields(defaults, :open)

  defp decode_fields(defaults, fields) do
    with {:ok, restored} <- restore_fields(defaults, fields) do
      normalize_fields(restored, fields)
    end
  end

  defp restore_fields(defaults, fields) do
    defaults
    |> Enum.sort_by(fn {key, _value} -> :erlang.term_to_binary(key) end)
    |> Enum.reduce_while({:ok, %{}}, fn {key, value}, {:ok, restored} ->
      name = if is_atom(key) or is_binary(key), do: to_string(key)

      case Map.fetch(fields, name) do
        {:ok, {canonical, schema}} ->
          case restore_schema_atoms(schema, value, [canonical]) do
            {:ok, value} -> {:cont, {:ok, Map.put(restored, key, value)}}
            {:error, _error} = error -> {:halt, error}
          end

        :error ->
          {:cont, {:ok, Map.put(restored, key, value)}}
      end
    end)
  end

  defp check_round_trip(value, decoded, _path) when value === decoded, do: :ok

  defp check_round_trip(value, decoded, path)
       when is_map(value) and is_map(decoded) and map_size(value) == map_size(decoded) do
    Enum.reduce_while(value, :ok, fn {key, child}, :ok ->
      result =
        case Map.fetch(decoded, key) do
          {:ok, item} -> check_round_trip(child, item, [key | path])
          :error -> ambiguous_default([key | path])
        end

      case result do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp check_round_trip(value, decoded, path) when is_list(value) and is_list(decoded) do
    if length(value) == length(decoded) do
      value
      |> Enum.zip(decoded)
      |> Enum.with_index()
      |> Enum.reduce_while(:ok, fn {{left, right}, index}, :ok ->
        case check_round_trip(left, right, [index | path]) do
          :ok -> {:cont, :ok}
          error -> {:halt, error}
        end
      end)
    else
      ambiguous_default(path)
    end
  end

  defp check_round_trip(_value, _decoded, path), do: ambiguous_default(path)

  defp ambiguous_default(path),
    do: failure(:ambiguous_default, Enum.reverse(path), "Flow default changes value after storage")

  defp restore_schema_atoms(%Zoi.Types.Tuple{fields: fields}, value, path),
    do: restore_tuple_atoms(fields, value, path)

  defp restore_schema_atoms(schema, value, path) do
    case Joi.Schema.kind(schema) do
      :enum -> {:ok, restore_enum_atom(schema, value)}
      :literal -> {:ok, restore_literal_atom(schema, value)}
      :atom -> {:ok, restore_atom(value)}
      :map -> restore_map_atoms(schema, value, path)
      :array -> restore_array_atoms(schema, value, path)
      :union -> restore_union_atoms(schema, value, path)
      :discriminated_union -> restore_discriminated_union_atoms(schema, value, path)
      :intersection -> restore_intersection_atoms(schema, value, path)
      _ -> {:ok, value}
    end
  end

  defp restore_enum_atom(schema, value) when is_binary(value) do
    with {:ok, :atom, values} <- Joi.Schema.enum(schema) do
      Enum.find_value(values, value, fn {_name, atom} ->
        if Atom.to_string(atom) == value, do: atom
      end)
    else
      _ -> value
    end
  end

  defp restore_enum_atom(_schema, value), do: value

  defp restore_literal_atom(schema, value) when is_binary(value) do
    with {:ok, literal} <- Joi.Schema.literal(schema),
         true <- is_atom(literal) and literal not in [nil, true, false],
         true <- Atom.to_string(literal) == value do
      literal
    else
      _ -> value
    end
  end

  defp restore_literal_atom(_schema, value), do: value

  defp restore_atom(value) when is_binary(value) do
    String.to_existing_atom(value)
  rescue
    ArgumentError -> value
  end

  defp restore_atom(value), do: value

  defp restore_map_atoms(schema, value, path) when is_map(value) and not is_struct(value) do
    {:ok, fields} = Joi.Schema.fields(schema)

    if is_list(fields) do
      schemas = Map.new(fields, fn {key, field_schema} -> {to_string(key), {key, field_schema}} end)

      restore_map_entries(value, path, fn name, key, item ->
        case Map.get(schemas, name) do
          {canonical, field_schema} ->
            with {:ok, restored_item} <- restore_schema_atoms(field_schema, item, [canonical | path]) do
              {:ok, canonical, restored_item}
            end

          nil ->
            {:ok, key, item}
        end
      end)
    else
      value_type =
        case Joi.Schema.map_types(schema) do
          {:ok, _key_type, type} -> type
          :error -> nil
        end

      restore_map_entries(value, path, fn _name, key, item ->
        if value_type do
          with {:ok, restored_item} <- restore_schema_atoms(value_type, item, [field_path(key) | path]) do
            {:ok, key, restored_item}
          end
        else
          {:ok, key, item}
        end
      end)
    end
  end

  defp restore_map_atoms(_schema, value, _path), do: {:ok, value}

  defp restore_map_entries(value, path, restore_entry) do
    value
    |> Enum.sort_by(fn {key, _item} -> :erlang.term_to_binary(key) end)
    |> Enum.reduce_while({:ok, %{}, MapSet.new()}, fn {key, item}, {:ok, restored, seen} ->
      name = if is_atom(key) or is_binary(key), do: to_string(key)

      if not is_nil(name) and MapSet.member?(seen, name) do
        {:halt,
         failure(
           :duplicate_field,
           Enum.reverse([name | path]),
           "Flow default field is present more than once"
         )}
      else
        seen = if is_nil(name), do: seen, else: MapSet.put(seen, name)

        case restore_entry.(name, key, item) do
          {:ok, next_key, restored_item} ->
            {:cont, {:ok, Map.put(restored, next_key, restored_item), seen}}

          {:error, _error} = error ->
            {:halt, error}
        end
      end
    end)
    |> case do
      {:ok, restored, _seen} -> {:ok, restored}
      {:error, _error} = error -> error
    end
  end

  defp restore_array_atoms(schema, value, path) when is_list(value) do
    if List.improper?(value) do
      {:ok, value}
    else
      {:ok, inner} = Joi.Schema.inner(schema)
      restore_indexed(Enum.map(value, &{inner, &1}), path)
    end
  end

  defp restore_array_atoms(_schema, value, _path), do: {:ok, value}

  defp restore_tuple_atoms(fields, value, path)
       when is_list(fields) and is_tuple(value) and tuple_size(value) == length(fields) do
    with {:ok, restored} <- restore_indexed(Enum.zip(fields, Tuple.to_list(value)), path) do
      {:ok, List.to_tuple(restored)}
    end
  end

  defp restore_tuple_atoms(_fields, value, _path), do: {:ok, value}

  defp restore_indexed(pairs, path) do
    pairs
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {{item_schema, item}, index}, {:ok, acc} ->
      case restore_schema_atoms(item_schema, item, [index | path]) do
        {:ok, restored} -> {:cont, {:ok, [restored | acc]}}
        {:error, _error} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, restored} -> {:ok, Enum.reverse(restored)}
      {:error, _error} = error -> error
    end
  end

  defp restore_union_atoms(schema, value, path) do
    {:ok, schemas} = Joi.Schema.branches(schema)

    Enum.reduce_while(schemas, {:ok, value}, fn branch, _acc ->
      case restore_schema_atoms(branch, value, path) do
        {:error, _error} = error ->
          {:halt, error}

        {:ok, restored} ->
          if restored !== value and match?({:ok, _value}, parse(branch, restored, [])) do
            {:halt, {:ok, restored}}
          else
            {:cont, {:ok, value}}
          end
      end
    end)
  end

  defp restore_discriminated_union_atoms(%{field: field} = schema, value, path)
       when is_map(value) and not is_struct(value) do
    {:ok, schemas} = Joi.Schema.branches(schema)

    case fetch_discriminator(value, field, path) do
      {:ok, discriminator} ->
        case match_discriminated_branch(schemas, discriminator) do
          {:ok, branch} -> restore_schema_atoms(branch, value, path)
          :error -> restore_map_entries(value, path, fn _name, key, item -> {:ok, key, item} end)
        end

      :missing ->
        restore_map_entries(value, path, fn _name, key, item -> {:ok, key, item} end)

      {:error, _error} = error ->
        error
    end
  end

  defp restore_discriminated_union_atoms(_schema, value, _path), do: {:ok, value}

  defp fetch_discriminator(value, field, path) do
    field_name = to_string(field)

    matches =
      for {key, item} <- value,
          (is_atom(key) or is_binary(key)) and to_string(key) == field_name,
          do: item

    case matches do
      [] ->
        :missing

      [discriminator] ->
        {:ok, discriminator}

      [_first, _second | _rest] ->
        failure(
          :duplicate_field,
          Enum.reverse([field_name | path]),
          "Flow default field is present more than once"
        )
    end
  end

  defp match_discriminated_branch(schemas, discriminator) when is_map(schemas) do
    case Map.fetch(schemas, discriminator) do
      {:ok, branch} ->
        {:ok, branch}

      :error when is_binary(discriminator) ->
        Enum.find_value(schemas, :error, fn
          {key, branch} when is_atom(key) and key not in [nil, true, false] ->
            if Atom.to_string(key) == discriminator, do: {:ok, branch}

          _entry ->
            nil
        end)

      :error ->
        :error
    end
  end

  defp restore_intersection_atoms(schema, value, path) do
    {:ok, schemas} = Joi.Schema.branches(schema)

    Enum.reduce_while(schemas, {:ok, value}, fn branch, {:ok, current} ->
      case restore_schema_atoms(branch, current, path) do
        {:ok, next} -> {:cont, {:ok, next}}
        {:error, _error} = error -> {:halt, error}
      end
    end)
  end

  defp parse(schema, value, path) do
    case Joi.parse(schema, value, coerce: true) do
      {:ok, normalized} ->
        {:ok, normalized}

      {:error, [error | _] = errors} ->
        error_path = Enum.map(Map.get(error, :path, []), &field_path/1)

        failure(
          :invalid_value,
          path ++ error_path,
          "Flow default does not match its input schema",
          %{errors: Enum.map(errors, &Map.take(&1, [:path, :message, :code]))}
        )

      {:error, reason} ->
        failure(:invalid_value, path, "Flow default does not match its input schema", %{
          reason: inspect(reason)
        })
    end
  rescue
    error ->
      failure(:invalid_value, path, "Flow default validation failed", %{
        reason: Exception.message(error)
      })
  catch
    kind, reason ->
      failure(:invalid_value, path, "Flow default validation failed", %{
        failure_kind: kind,
        reason: inspect(reason)
      })
  end

  defp portable(value, _path)
       when is_nil(value) or is_boolean(value) or is_number(value) or is_binary(value) or
              is_atom(value),
       do: :ok

  defp portable(value, path) when is_list(value) do
    if List.improper?(value) do
      failure(:non_portable_default, Enum.reverse(path), "Flow defaults must contain portable data")
    else
      value
      |> Enum.with_index()
      |> Enum.reduce_while(:ok, fn {item, index}, :ok ->
        case portable(item, [index | path]) do
          :ok -> {:cont, :ok}
          {:error, _error} = error -> {:halt, error}
        end
      end)
    end
  end

  defp portable(value, path) when is_map(value) and not is_struct(value) do
    value
    |> Enum.sort_by(fn {key, _item} -> :erlang.term_to_binary(key) end)
    |> Enum.reduce_while(:ok, fn {key, item}, :ok ->
      if is_atom(key) or is_binary(key) do
        case portable(item, [field_path(key) | path]) do
          :ok -> {:cont, :ok}
          {:error, _error} = error -> {:halt, error}
        end
      else
        {:halt,
         failure(
           :non_portable_default,
           Enum.reverse([field_path(key) | path]),
           "Flow default map keys must be atoms or strings"
         )}
      end
    end)
  end

  defp portable(_value, path),
    do: failure(:non_portable_default, Enum.reverse(path), "Flow defaults must contain portable data")

  defp json(value, _path)
       when is_nil(value) or is_boolean(value) or is_number(value) or is_binary(value),
       do: {:ok, value}

  defp json(value, _path) when is_atom(value), do: {:ok, Atom.to_string(value)}

  defp json(value, path) when is_list(value) do
    value
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {item, index}, {:ok, encoded} ->
      case json(item, [index | path]) do
        {:ok, item} -> {:cont, {:ok, [item | encoded]}}
        {:error, _error} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, encoded} -> {:ok, Enum.reverse(encoded)}
      error -> error
    end
  end

  defp json(value, path) when is_map(value) and not is_struct(value) do
    value
    |> Enum.sort_by(fn {key, _item} -> :erlang.term_to_binary(key) end)
    |> Enum.reduce_while({:ok, %{}}, fn {key, item}, {:ok, encoded} ->
      name = if is_atom(key) or is_binary(key), do: to_string(key)

      cond do
        is_nil(name) ->
          {:halt,
           failure(
             :non_portable_default,
             Enum.reverse([field_path(key) | path]),
             "Flow default map keys must be atoms or strings"
           )}

        Map.has_key?(encoded, name) ->
          {:halt,
           failure(
             :duplicate_field,
             Enum.reverse([name | path]),
             "Flow default field is present more than once"
           )}

        true ->
          case json(item, [name | path]) do
            {:ok, item} -> {:cont, {:ok, Map.put(encoded, name, item)}}
            {:error, _error} = error -> {:halt, error}
          end
      end
    end)
  end

  defp field_path(key) when is_atom(key) or is_binary(key), do: key
  defp field_path(key), do: inspect(key, limit: 10, printable_limit: 100)

  defp failure(code, path, message, details \\ %{}) do
    {:error,
     Error.validation_error(
       message,
       details
       |> Map.put(:code, code)
       |> Map.put(:path, path)
     )}
  end
end
