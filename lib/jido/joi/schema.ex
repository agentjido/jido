defmodule Jido.Joi.Schema do
  @moduledoc false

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

  @spec schema?(term()) :: boolean()
  def schema?(value), do: is_struct(value) and not is_nil(Zoi.Type.impl_for(value))

  # Map iteration depends on the VM's atom table. Object field order must not
  # enter generated module code or durable fingerprints. Keep ordered schema
  # branches, keyword fields, effects, and default data in their original order.
  @doc false
  @spec canonicalize_fields(term()) :: term()
  def canonicalize_fields(%module{fields: fields} = schema)
      when module in [Zoi.Types.Map, Zoi.Types.Struct] and is_list(fields) do
    normalized =
      schema
      |> Map.from_struct()
      |> Map.delete(:fields)
      |> canonicalize_fields()
      |> Map.put(:fields, fields |> canonicalize_fields() |> Enum.sort_by(&elem(&1, 0)))

    struct!(module, normalized)
  end

  def canonicalize_fields(%_{} = schema), do: canonicalize_struct(schema)

  def canonicalize_fields(value) when is_map(value),
    do: Map.new(value, fn {key, child} -> {key, canonicalize_fields(child)} end)

  def canonicalize_fields([head | tail]),
    do: [canonicalize_fields(head) | canonicalize_fields(tail)]

  def canonicalize_fields(value) when is_tuple(value),
    do: value |> Tuple.to_list() |> Enum.map(&canonicalize_fields/1) |> List.to_tuple()

  def canonicalize_fields(value), do: value

  defp canonicalize_struct(%module{} = schema),
    do: module |> struct!(schema |> Map.from_struct() |> canonicalize_fields())

  @spec kind(term()) :: kind()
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

  @spec map_shaped?(term()) :: boolean()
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

  @spec fields(term()) :: {:ok, term()} | :error
  def fields(%Zoi.Types.Map{fields: fields}), do: {:ok, fields}
  def fields(%Zoi.Types.Struct{fields: fields}), do: {:ok, fields}
  def fields(%Zoi.Types.Keyword{fields: fields}), do: {:ok, fields}
  def fields(_), do: :error

  @spec map_types(term()) :: {:ok, Zoi.schema(), Zoi.schema()} | :error
  def map_types(%Zoi.Types.Map{key_type: key_type, value_type: value_type}),
    do: {:ok, key_type, value_type}

  def map_types(_), do: :error

  @spec unknown_keys(term()) :: term()
  def unknown_keys(%{unrecognized_keys: mode}), do: mode
  def unknown_keys(_), do: :error

  @spec literal(term()) :: {:ok, term()} | :error
  def literal(%Zoi.Types.Literal{value: value}), do: {:ok, value}
  def literal(_), do: :error

  @spec put_fields(schema, term()) :: schema when schema: Zoi.schema()
  def put_fields(%Zoi.Types.Map{} = schema, fields), do: %{schema | fields: fields}
  def put_fields(%Zoi.Types.Struct{} = schema, fields), do: %{schema | fields: fields}
  def put_fields(%Zoi.Types.Keyword{} = schema, fields), do: %{schema | fields: fields}

  @spec inner(term()) :: {:ok, Zoi.schema()} | :error
  def inner(%Zoi.Types.Array{inner: inner}), do: {:ok, inner}
  def inner(%Zoi.Types.Codec{to: inner}), do: {:ok, inner}
  def inner(_), do: :error

  @spec put_inner(schema, Zoi.schema()) :: schema when schema: Zoi.schema()
  def put_inner(%Zoi.Types.Array{} = schema, inner), do: %{schema | inner: inner}

  @spec branches(term()) :: {:ok, [Zoi.schema()]} | :error
  def branches(%Zoi.Types.Union{schemas: schemas}), do: {:ok, schemas}
  def branches(%Zoi.Types.Intersection{schemas: schemas}), do: {:ok, schemas}
  def branches(%Zoi.Types.DiscriminatedUnion{schemas: schemas}), do: {:ok, schemas}
  def branches(_), do: :error

  @spec enum(term()) :: {:ok, term(), term()} | :error
  def enum(%Zoi.Types.Enum{enum_type: type, values: values}), do: {:ok, type, values}
  def enum(_), do: :error

  @spec struct_module(term()) :: {:ok, module()} | :error
  def struct_module(%Zoi.Types.Struct{module: module}), do: {:ok, module}
  def struct_module(_), do: :error

  @spec coerce?(map()) :: term()
  def coerce?(schema), do: Map.get(schema, :coerce, false)

  @spec effects(term()) :: term()
  def effects(%Zoi.Types.Meta{effects: effects}), do: effects
  def effects(%{meta: %Zoi.Types.Meta{effects: effects}}), do: effects
  def effects(_), do: []

  @spec forbidden_state_type?(term()) :: boolean()
  def forbidden_state_type?(schema), do: kind(schema) in [:codec, :lazy, :string_boolean]

  @spec transform_effect?(term()) :: boolean()
  def transform_effect?({:transform, _}), do: true
  def transform_effect?(_), do: false

  @spec validate_stored(term()) :: :ok | {:error, String.t()}
  def validate_stored(schema) do
    if schema?(schema),
      do: validate_stored_value(schema, []),
      else: stored_error("expected a Joi schema", [])
  end

  @spec close(term()) :: term()
  def close(schema), do: rewrite_unknown_keys(schema, :error)

  # Resolve JSON field names in the branch that parses them. Global coercion
  # also converts scalar values and can select the wrong union alternative.
  @spec close_json(term()) :: term()
  def close_json(schema), do: rewrite_unknown_keys(schema, :json)

  @doc false
  @spec validate_closed_fields(map(), [term()], term()) :: :ok | {:error, Zoi.Error.t()}
  def validate_closed_fields(value, allowed, _opts) when is_map(value) do
    case Map.keys(value) -- allowed do
      [] -> :ok
      [key | _rest] -> {:error, Zoi.Error.unrecognized_key(key)}
    end
  end

  defp validate_stored_value(%_{} = value, path) do
    if schema?(value) do
      validate_stored_schema(value, path)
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

  defp validate_stored_schema(value, path) do
    effects = effects(value)

    cond do
      coerce?(value) ->
        stored_error("stored schemas cannot coerce values", path)

      forbidden_state_type?(value) ->
        stored_error("stored schemas cannot use conversion or dynamic types", path)

      not is_list(effects) or List.improper?(effects) ->
        stored_error("schema effects must be a proper list", path ++ [:meta, :effects])

      Enum.any?(effects, &transform_effect?/1) ->
        stored_error("stored schemas cannot transform values", path)

      true ->
        validate_stored_fields(value, path)
    end
  end

  defp validate_stored_fields(value, path) do
    cond do
      Map.get(value, :unrecognized_keys) == :strip ->
        stored_error("stored schemas cannot strip undeclared fields", path)

      Map.get(value, :prefix_items, []) != [] ->
        stored_error("stored schemas do not support array prefix items", path)

      Map.get(value, :pattern_properties, []) != [] ->
        stored_error("stored schemas do not support map pattern properties", path)

      true ->
        value |> Map.from_struct() |> validate_stored_value(path)
    end
  end

  defp validate_stored_list([], _path, _index), do: :ok

  defp validate_stored_list([value | rest], path, index) when is_list(rest) do
    with :ok <- validate_stored_value(value, path ++ [index]),
         do: validate_stored_list(rest, path, index + 1)
  end

  defp validate_stored_list(_improper, path, index),
    do: stored_error("stored schemas cannot contain improper lists", path ++ [index])

  defp rewrite_unknown_keys(%Zoi.Types.Lazy{} = lazy, :json) do
    %{lazy | fun: fn -> lazy |> resolve_lazy() |> close_json() end}
  end

  defp rewrite_unknown_keys(%Zoi.Types.Intersection{schemas: schemas} = intersection, mode) do
    if Enum.all?(schemas, &field_map?/1) do
      allowed = schemas |> Enum.flat_map(&field_keys/1) |> Enum.uniq()

      schemas = Enum.map(schemas, &intersection_branch(&1, mode, allowed))

      effect = {:refine, {__MODULE__, :validate_closed_fields, [allowed]}}
      meta = %{intersection.meta | effects: intersection.meta.effects ++ [effect]}
      %{intersection | schemas: schemas, meta: meta}
    else
      rewrite_struct_unknown_keys(intersection, mode)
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

  defp intersection_branch(schema, mode, allowed) do
    branch = %{rewrite_unknown_keys(schema, mode) | unrecognized_keys: :preserve}

    # Each branch preserves its siblings' keys. Remove the raw JSON
    # copies of atom fields before merging the parsed branches.
    if mode == :json do
      aliases = for key <- allowed, is_atom(key), do: Atom.to_string(key)
      Zoi.transform(branch, fn value -> {:ok, Map.drop(value, aliases)} end)
    else
      branch
    end
  end

  defp rewrite_struct_unknown_keys(value, mode) do
    fields =
      value
      |> Map.from_struct()
      |> Map.new(fn {key, child} -> {key, rewrite_unknown_keys(child, mode)} end)

    value
    |> then(&struct!(&1.__struct__, fields))
    |> put_unknown_keys_if_supported(mode)
  end

  defp put_unknown_keys_if_supported(%Zoi.Types.DiscriminatedUnion{} = schema, :json),
    do: %{schema | coerce: true}

  defp put_unknown_keys_if_supported(%type{fields: fields} = schema, :json)
       when type in [Zoi.Types.Map, Zoi.Types.Struct] and is_list(fields),
       do: %{schema | unrecognized_keys: :error, coerce: true}

  defp put_unknown_keys_if_supported(schema, :json), do: put_unknown_keys_if_supported(schema, :error)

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
end
