defmodule Jido.Schema do
  @moduledoc """
  Checks Zoi schemas and values at Jido's stored-state and definition boundaries.

  Use `Zoi` to declare schemas and parse external input. Use `initialize/2` to
  add checked defaults to new stored values and `validate/2` to check existing
  values without changing them.
  """

  @type schema :: Zoi.schema()
  @type input :: Zoi.input()
  @type result :: Zoi.result()
  @type error :: Zoi.Error.t()

  @type kind ::
          :any
          | :array
          | :atom
          | :codec
          | :discriminated_union
          | :enum
          | :integer
          | :intersection
          | :keyword
          | :lazy
          | :literal
          | :map
          | :meta
          | :string_boolean
          | :struct
          | :union
          | :other
          | :not_schema

  def schema?(value), do: is_struct(value) and not is_nil(Zoi.Type.impl_for(value))

  # Map iteration depends on the VM's atom table. Object field order must not
  # enter generated module code or durable fingerprints. Keep ordered schema
  # branches, keyword fields, effects, and default data in their original order.
  @doc false
  def canonicalize(%module{fields: fields} = schema)
      when module in [Zoi.Types.Map, Zoi.Types.Struct] and is_list(fields) do
    normalized =
      schema
      |> Map.from_struct()
      |> Map.delete(:fields)
      |> canonicalize()
      |> Map.put(:fields, fields |> canonicalize() |> Enum.sort_by(&elem(&1, 0)))

    struct!(module, normalized)
  end

  def canonicalize(%_{} = schema), do: canonicalize_struct(schema)

  def canonicalize(value) when is_map(value),
    do: Map.new(value, fn {key, child} -> {key, canonicalize(child)} end)

  def canonicalize([head | tail]),
    do: [canonicalize(head) | canonicalize(tail)]

  def canonicalize(value) when is_tuple(value),
    do: value |> Tuple.to_list() |> Enum.map(&canonicalize/1) |> List.to_tuple()

  def canonicalize(value), do: value

  defp canonicalize_struct(%module{} = schema),
    do: module |> struct!(schema |> Map.from_struct() |> canonicalize())

  def kind(%Zoi.Types.Any{}), do: :any
  def kind(%Zoi.Types.Array{}), do: :array
  def kind(%Zoi.Types.Atom{}), do: :atom
  def kind(%Zoi.Types.Codec{}), do: :codec
  def kind(%Zoi.Types.DiscriminatedUnion{}), do: :discriminated_union
  def kind(%Zoi.Types.Enum{}), do: :enum
  def kind(%Zoi.Types.Integer{}), do: :integer
  def kind(%Zoi.Types.Intersection{}), do: :intersection
  def kind(%Zoi.Types.Keyword{}), do: :keyword
  def kind(%Zoi.Types.Lazy{}), do: :lazy
  def kind(%Zoi.Types.Literal{}), do: :literal
  def kind(%Zoi.Types.Map{}), do: :map
  def kind(%Zoi.Types.Meta{}), do: :meta
  def kind(%Zoi.Types.StringBoolean{}), do: :string_boolean
  def kind(%Zoi.Types.Struct{}), do: :struct
  def kind(%Zoi.Types.Union{}), do: :union
  def kind(value), do: if(schema?(value), do: :other, else: :not_schema)

  def map_shaped?(%Zoi.Types.Map{}), do: true
  def map_shaped?(%Zoi.Types.Struct{}), do: true
  def map_shaped?(%Zoi.Types.Any{}), do: true
  def map_shaped?(%Zoi.Types.DiscriminatedUnion{}), do: true

  def map_shaped?(%Zoi.Types.Lazy{} = schema) do
    case resolve_lazy(schema) do
      %Zoi.Types.Lazy{} -> false
      resolved -> map_shaped?(resolved)
    end
  rescue
    _ -> false
  end

  def map_shaped?(%Zoi.Types.Literal{value: value}), do: is_map(value)

  def map_shaped?(%Zoi.Types.Union{schemas: schemas}),
    do: Enum.any?(schemas, &map_shaped?/1)

  def map_shaped?(%Zoi.Types.Intersection{schemas: schemas}),
    do: Enum.all?(schemas, &map_shaped?/1)

  def map_shaped?(%Zoi.Types.Codec{from: from, to: to}),
    do: map_shaped?(from) and map_shaped?(to)

  def map_shaped?(_), do: false

  def fields(%Zoi.Types.Map{fields: fields}), do: {:ok, fields}
  def fields(%Zoi.Types.Struct{fields: fields}), do: {:ok, fields}
  def fields(%Zoi.Types.Keyword{fields: fields}), do: {:ok, fields}
  def fields(_), do: :error

  def map_types(%Zoi.Types.Map{key_type: key_type, value_type: value_type}),
    do: {:ok, key_type, value_type}

  def map_types(_), do: :error

  def unknown_keys(%{unrecognized_keys: mode}), do: mode
  def unknown_keys(_), do: :error

  def literal(%Zoi.Types.Literal{value: value}), do: {:ok, value}
  def literal(_), do: :error

  def put_fields(%Zoi.Types.Map{} = schema, fields), do: %{schema | fields: fields}
  def put_fields(%Zoi.Types.Struct{} = schema, fields), do: %{schema | fields: fields}
  def put_fields(%Zoi.Types.Keyword{} = schema, fields), do: %{schema | fields: fields}

  def inner(%Zoi.Types.Array{inner: inner}), do: {:ok, inner}
  def inner(%Zoi.Types.Codec{to: inner}), do: {:ok, inner}
  def inner(_), do: :error

  def put_inner(%Zoi.Types.Array{} = schema, inner), do: %{schema | inner: inner}

  def branches(%Zoi.Types.Union{schemas: schemas}), do: {:ok, schemas}
  def branches(%Zoi.Types.Intersection{schemas: schemas}), do: {:ok, schemas}
  def branches(%Zoi.Types.DiscriminatedUnion{schemas: schemas}), do: {:ok, schemas}
  def branches(_), do: :error

  def enum(%Zoi.Types.Enum{enum_type: type, values: values}), do: {:ok, type, values}
  def enum(_), do: :error

  def struct_module(%Zoi.Types.Struct{module: module}), do: {:ok, module}
  def struct_module(_), do: :error

  def coerce?(schema), do: Map.get(schema, :coerce, false)

  def effects(%Zoi.Types.Meta{effects: effects}), do: effects
  def effects(%{meta: %Zoi.Types.Meta{effects: effects}}), do: effects
  def effects(_), do: []

  def forbidden_state_type?(schema), do: kind(schema) in [:codec, :lazy, :string_boolean]

  def transform_effect?({:transform, _}), do: true
  def transform_effect?(_), do: false

  def validate_stored(schema) do
    if schema?(schema),
      do: validate_stored_value(schema, []),
      else: stored_error("expected a Zoi schema", [])
  end

  def close(schema), do: rewrite_unknown_keys(schema, :error)

  @doc false
  def validate_closed_fields(value, allowed, _opts) when is_map(value) do
    case Map.keys(value) -- allowed do
      [] -> :ok
      [key | _rest] -> {:error, Zoi.Error.unrecognized_key(key)}
    end
  end

  defp validate_stored_value(%_{} = value, path) do
    if schema?(value) do
      cond do
        coerce?(value) ->
          stored_error("stored schemas cannot coerce values", path)

        forbidden_state_type?(value) ->
          stored_error("stored schemas cannot use conversion or dynamic types", path)

        Enum.any?(effects(value), &transform_effect?/1) ->
          stored_error("stored schemas cannot transform values", path)

        Map.get(value, :unrecognized_keys) == :strip ->
          stored_error("stored schemas cannot strip undeclared fields", path)

        Map.get(value, :prefix_items, []) != [] ->
          stored_error("stored schemas do not support array prefix items", path)

        Map.get(value, :pattern_properties, []) != [] ->
          stored_error("stored schemas do not support map pattern properties", path)

        true ->
          value |> Map.from_struct() |> validate_stored_value(path)
      end
    else
      value |> Map.from_struct() |> validate_stored_value(path)
    end
  end

  defp validate_stored_value(value, path) when is_map(value) do
    Enum.reduce_while(value, :ok, fn {key, child}, :ok ->
      case validate_stored_value(child, path ++ [key]) do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp validate_stored_value(value, path) when is_list(value),
    do: validate_stored_list(value, path, 0)

  defp validate_stored_value(value, path) when is_tuple(value),
    do: value |> Tuple.to_list() |> validate_stored_list(path, 0)

  defp validate_stored_value(_value, _path), do: :ok

  defp validate_stored_list([], _path, _index), do: :ok

  defp validate_stored_list([value | rest], path, index) when is_list(rest) do
    with :ok <- validate_stored_value(value, path ++ [index]),
         do: validate_stored_list(rest, path, index + 1)
  end

  defp validate_stored_list(_improper, path, index),
    do: stored_error("stored schemas cannot contain improper lists", path ++ [index])

  defp rewrite_unknown_keys(%Zoi.Types.Intersection{schemas: schemas} = intersection, :error) do
    if Enum.all?(schemas, &field_map?/1) do
      allowed = schemas |> Enum.flat_map(&field_keys/1) |> Enum.uniq()

      schemas =
        Enum.map(schemas, fn schema ->
          schema = rewrite_unknown_keys(schema, :error)
          %{schema | unrecognized_keys: :preserve}
        end)

      effect = {:refine, {__MODULE__, :validate_closed_fields, [allowed]}}
      meta = %{intersection.meta | effects: intersection.meta.effects ++ [effect]}
      %{intersection | schemas: schemas, meta: meta}
    else
      rewrite_struct_unknown_keys(intersection, :error)
    end
  end

  defp rewrite_unknown_keys(%_{} = value, mode),
    do: rewrite_struct_unknown_keys(value, mode)

  defp rewrite_unknown_keys(value, mode) when is_map(value),
    do: Map.new(value, fn {key, child} -> {key, rewrite_unknown_keys(child, mode)} end)

  defp rewrite_unknown_keys(value, mode) when is_list(value),
    do: Enum.map(value, &rewrite_unknown_keys(&1, mode))

  defp rewrite_unknown_keys(value, mode) when is_tuple(value) do
    value
    |> Tuple.to_list()
    |> Enum.map(&rewrite_unknown_keys(&1, mode))
    |> List.to_tuple()
  end

  defp rewrite_unknown_keys(value, _mode), do: value

  defp rewrite_struct_unknown_keys(value, mode) do
    fields =
      value
      |> Map.from_struct()
      |> Map.new(fn {key, child} -> {key, rewrite_unknown_keys(child, mode)} end)

    value
    |> then(&struct!(&1.__struct__, fields))
    |> put_unknown_keys_if_supported(mode)
  end

  defp put_unknown_keys_if_supported(%Zoi.Types.Map{} = schema, mode),
    do: %{schema | unrecognized_keys: mode}

  defp put_unknown_keys_if_supported(%Zoi.Types.Struct{} = schema, mode),
    do: %{schema | unrecognized_keys: mode}

  defp put_unknown_keys_if_supported(%Zoi.Types.Keyword{} = schema, mode),
    do: %{schema | unrecognized_keys: mode}

  defp put_unknown_keys_if_supported(schema, _mode), do: schema

  defp field_map?(%Zoi.Types.Map{fields: fields}), do: is_list(fields)
  defp field_map?(_schema), do: false

  defp field_keys(%Zoi.Types.Map{fields: fields}), do: Enum.map(fields, &elem(&1, 0))

  defp resolve_lazy(%Zoi.Types.Lazy{fun: {module, function, args}}),
    do: apply(module, function, args)

  defp resolve_lazy(%Zoi.Types.Lazy{fun: fun}), do: fun.()

  defp stored_error(reason, []), do: {:error, reason}
  defp stored_error(reason, path), do: {:error, "#{reason} at #{inspect(path)}"}

  @doc "Checks that a schema is safe for stored values."
  @spec validate_stored_schema(schema()) :: :ok | {:error, String.t()}
  def validate_stored_schema(schema) do
    with :ok <- __MODULE__.validate_stored(schema),
         do: validate_static(schema)
  end

  @doc "Initialize stored state with checked defaults."
  @spec initialize(schema(), input()) :: result()
  def initialize(schema, input) do
    case validate_stored_schema(schema) do
      :ok -> Jido.Schema.Runtime.initialize(schema, input)
      {:error, reason} -> stored_schema_error(reason)
    end
  end

  @doc "Validate an existing stored value without changing it."
  @spec validate(schema(), input()) :: :ok | {:error, [error()]}
  def validate(schema, value) do
    case validate_stored_schema(schema) do
      :ok -> Jido.Schema.Runtime.validate(schema, value)
      {:error, reason} -> stored_schema_error(reason)
    end
  end

  @doc "Checks that authoring data contains no runtime-only values or dynamic schema effects."
  @spec validate_static(term()) :: :ok | {:error, String.t()}
  def validate_static(term), do: validate_static_value(term, [])

  @doc "Returns the stable code from one schema issue."
  @spec error_code(error()) :: atom()
  def error_code(%{code: code}), do: code

  @doc "Returns the data path from one schema issue."
  @spec error_path(error()) :: [term()]
  def error_path(%{path: path}), do: path

  @doc "Returns the message from one schema issue."
  @spec error_message(error()) :: String.t()
  def error_message(%{message: message}), do: message

  @doc "Reports whether parsing would change an existing stored value."
  @spec changed_value?(error()) :: boolean()
  def changed_value?(%{code: :joi_changed_value}), do: true
  def changed_value?(_error), do: false

  defp validate_static_value(term, path) when is_function(term),
    do: static_error("anonymous functions are not supported", path)

  defp validate_static_value(term, path)
       when is_pid(term) or is_port(term) or is_reference(term),
       do: static_error("runtime process values are not supported", path)

  defp validate_static_value(term, path) when is_map(term) do
    case __MODULE__.kind(term) do
      :lazy ->
        static_error("lazy schemas are not supported", path)

      :meta ->
        with :ok <- validate_static_effects(__MODULE__.effects(term), path ++ [:effects]) do
          term
          |> Map.from_struct()
          |> Map.delete(:effects)
          |> validate_static_value(path)
        end

      _other ->
        term
        |> Map.to_list()
        |> Enum.sort_by(fn {key, _value} -> :erlang.term_to_binary(key) end)
        |> validate_static_pairs(path)
    end
  end

  defp validate_static_value(term, path) when is_list(term),
    do: validate_static_list(term, path, 0)

  defp validate_static_value(term, path) when is_tuple(term),
    do: validate_static_list(Tuple.to_list(term), path, 0)

  defp validate_static_value(_term, _path), do: :ok

  defp validate_static_pairs([], _path), do: :ok

  defp validate_static_pairs([{key, value} | rest], path) do
    with :ok <- validate_static_value(key, path ++ [:key]),
         :ok <- validate_static_value(value, path ++ [key]),
         do: validate_static_pairs(rest, path)
  end

  defp validate_static_list([], _path, _index), do: :ok

  defp validate_static_list([value | rest], path, index) when is_list(rest) do
    with :ok <- validate_static_value(value, path ++ [index]),
         do: validate_static_list(rest, path, index + 1)
  end

  defp validate_static_list([value | _tail], path, index) do
    with :ok <- validate_static_value(value, path ++ [index]),
         do: static_error("improper list tails are not supported", path ++ [index + 1])
  end

  defp validate_static_effects(effects, path) when is_list(effects) do
    effects
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {effect, index}, :ok ->
      case validate_static_effect(effect, path ++ [index]) do
        :ok -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp validate_static_effects(_effects, path),
    do: static_error("schema effects must be a list", path)

  defp validate_static_effect({kind, {module, function, args}}, path)
       when kind in [:refine, :transform] and is_atom(module) and is_atom(function) and
              is_list(args),
       do: validate_static_value(args, path ++ [1, 2])

  defp validate_static_effect({kind, effect}, path)
       when kind in [:refine, :transform] and is_function(effect),
       do: static_error("anonymous functions are not supported", path ++ [1])

  defp validate_static_effect(_effect, path),
    do: static_error("custom schema effects must use {Module, :function, args} MFA values", path)

  defp static_error(reason, []), do: {:error, reason}
  defp static_error(reason, path), do: {:error, "#{reason} at #{inspect(path)}"}

  defp stored_schema_error(reason) do
    {:error,
     [
       Zoi.Error.new(
         code: :joi_invalid_stored_schema,
         message: reason
       )
     ]}
  end
end
