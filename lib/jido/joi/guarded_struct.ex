defmodule Jido.Joi.GuardedStruct do
  @moduledoc """
  Imports a GuardedStruct 0.1.12 declaration for external input or Action output.

  Add `{:guarded_struct, "~> 0.1.12"}` to the application on Elixir 1.20.
  Use `Jido.Joi.from!(Jido.Joi.GuardedStruct, MyQuery)` with a trusted module.
  The result is a closed object. Parsing returns plain maps. Unknown keys,
  explicit nulls and ambiguous atom/string keys are errors. Only the builder
  supplies defaults. Its transform makes this schema unsuitable for storage.
  """
  @behaviour Jido.Joi.Adapter
  alias Jido.Joi

  @compile {:no_warn_undefined, [GuardedStruct.Info, GuardedStruct.Validate]}
  @types %{
    "String.t()" => :string,
    ":string" => :string,
    "integer()" => :integer,
    ":integer" => :integer,
    "boolean()" => :boolean,
    ":boolean" => :boolean
  }

  @impl true
  def schema(module, []) when is_atom(module) do
    if Code.ensure_loaded?(GuardedStruct.Info) do
      with {:ok, shape} <- object(module, [], []) do
        {:ok, Joi.transform(shape, {__MODULE__, :build, [module, shape]})}
      end
    else
      {:error, "add :guarded_struct ~> 0.1.12 to your application on Elixir 1.20"}
    end
  end

  def schema(_, _), do: {:error, "expected a GuardedStruct module without options"}

  defp object(module, path, parents) do
    cond do
      module in parents ->
        unsupported(module, path, "recursive declaration")

      not match?({:module, _}, Code.ensure_compiled(module)) or
          not function_exported?(module, :__guarded_information__, 0) ->
        unsupported(module, path, "expected a compiled GuardedStruct module")

      true ->
        info = GuardedStruct.Info.describe(module)

        if supported?(module, info) do
          fields(module, info.fields, path, [module | parents])
        else
          unsupported(module, path, "unsupported shape or custom callbacks")
        end
    end
  end

  defp supported?(module, info) do
    info.shape == :struct and not function_exported?(module, :validator, 2) and
      not function_exported?(module, :main_validator, 1) and
      module.__guarded_derive_extensions_opt__() in [nil, []] and
      empty?(info.options, [:main_validator, :validate_derive, :sanitize_derive])
  end

  defp empty?(map, keys), do: Enum.all?(keys, &(Map.get(map, &1) in [nil, false, []]))

  defp fields(module, declarations, path, parents) do
    Enum.reduce_while(declarations, {:ok, %{}}, fn field, {:ok, acc} ->
      case field_schema(module, field, path ++ [field.name], parents) do
        {:ok, schema} ->
          {:cont, {:ok, Map.put(acc, field.name, field_presence(field, schema))}}

        error ->
          {:halt, error}
      end
    end)
    |> case do
      {:ok, fields} -> {:ok, Joi.object(fields, unrecognized_keys: :error)}
      error -> error
    end
  end

  defp field_presence(%{enforce?: true}, schema), do: schema
  defp field_presence(_, schema), do: Joi.optional(schema)

  defp field_schema(module, field, path, parents) do
    cond do
      field.kind not in [:field, :sub_field] or
          not empty?(field, [:auto, :from, :on, :domain, :validator, :struct, :structs, :main_validator]) ->
        unsupported(module, path, "unsupported field or callback")

      field.kind == :sub_field and is_nil(field.default) and is_nil(field.derive) ->
        object(field.sub_module, path, parents)

      field.kind == :field ->
        scalar(module, field, path, @types[field.type])

      true ->
        unsupported(module, path, "unsupported child declaration")
    end
  end

  defp scalar(module, field, path, type) do
    cond do
      is_nil(type) ->
        unsupported(module, path, "unsupported type #{field.type}")

      not valid_rules?(field.__derive_ops__, type) ->
        unsupported(module, path, "unsupported derive")

      true ->
        schema = apply(Joi, type, [])

        if valid_default?(module, field, schema) do
          {:ok, schema}
        else
          unsupported(module, path, "invalid or required default")
        end
    end
  end

  defp valid_default?(_, %{default: nil}, _), do: true
  defp valid_default?(_, %{enforce?: true}, _), do: false

  defp valid_default?(module, field, schema) do
    Joi.validate(schema, field.default) == :ok and
      match?({:ok, _}, GuardedStruct.Validate.field(module, field.name, field.default, mode: :isolated))
  end

  defp valid_rules?(nil, _type), do: true

  defp valid_rules?(ops, type) do
    Enum.all?(ops, fn
      {:sanitize, [:trim]} -> type == :string
      {:validate, rules} -> Enum.all?(rules, &valid_rule?(&1, type))
      {_, []} -> true
      _ -> false
    end)
  end

  defp valid_rule?({:min_len, n}, :string), do: is_integer(n) and n >= 0
  defp valid_rule?(rule, type), do: rule == type

  defp unsupported(module, path, reason), do: {:error, "#{inspect(module)} at #{inspect(path)}: #{reason}"}

  @doc false
  def build(input, module, shape, ctx: ctx) do
    with [] <- raw_errors(ctx.input, shape, []),
         {:ok, %^module{} = result} <- module.builder(input) do
      Joi.parse(shape, plain(result, input))
    else
      [_ | _] = errors -> {:error, errors}
      {:error, [_ | _] = errors} -> {:error, flatten(errors, [])}
      _ -> failure()
    end
  rescue
    _ -> failure()
  end

  # A coercing parse can collapse two keys or convert nil to an empty string.
  defp raw_errors(input, %Zoi.Types.Map{fields: fields}, path) when is_map(input) do
    Enum.flat_map(fields, fn {key, type} ->
      case Map.take(input, [key, Atom.to_string(key)]) |> Map.values() do
        [_, _] -> [issue(path ++ [key], :duplicate_key, "ambiguous field")]
        [nil] -> [issue(path ++ [key], :invalid_type, "null is not allowed")]
        [value] -> raw_errors(value, type, path ++ [key])
        [] -> []
      end
    end)
  end

  defp raw_errors(_, _, _), do: []

  defp plain(%_{} = result, input) do
    for {key, value} <- Map.from_struct(result),
        not is_nil(value) or Map.has_key?(input, key),
        into: %{},
        do: {key, plain(value, input[key])}
  end

  defp plain(value, _), do: value

  defp flatten(errors, path) do
    Enum.flat_map(errors, fn
      %{field: key, errors: nested} -> flatten(nested, path ++ [key])
      %{field: key, action: action} -> [issue(path ++ [key], action, "GuardedStruct validation failed: #{action}")]
    end)
  end

  defp failure, do: {:error, [issue([], :invalid_result, "GuardedStruct builder failed")]}
  defp issue(path, code, message), do: Zoi.Error.new(code: code, path: path, issue: {message, []})
end
