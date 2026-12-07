defmodule Jido.Joi.Runtime do
  @moduledoc false

  alias Zoi.Types.Meta

  defstruct [:schema, :initialize_node, :stored_node]

  @type t :: %__MODULE__{
          schema: Zoi.schema(),
          initialize_node: Jido.Joi.Runtime.PolicyNode.t(),
          stored_node: Jido.Joi.Runtime.PolicyNode.t()
        }

  defmodule PolicyNode do
    @moduledoc false
    defstruct [
      :schema,
      :prepared,
      :mode,
      :meta,
      :field_defaults,
      :keyword?,
      :intersection_nodes
    ]

    @type t :: %__MODULE__{
            schema: Zoi.schema(),
            prepared: Zoi.schema() | nil,
            mode: :initialize | :stored,
            meta: Meta.t(),
            field_defaults: [{term(), term()}],
            keyword?: boolean(),
            intersection_nodes: [t()] | nil
          }
  end

  defimpl Zoi.Type, for: Jido.Joi.Runtime.PolicyNode do
    def parse(node, input, _opts) do
      Jido.Joi.Runtime.parse_node(node, input)
    end
  end

  @spec prepare(Zoi.schema()) :: t()
  def prepare(schema) do
    %__MODULE__{
      schema: schema,
      initialize_node: build_node(schema, :initialize),
      stored_node: build_node(schema, :stored)
    }
  end

  def initialize(%__MODULE__{initialize_node: node}, input), do: initialize_node(node, input)
  def initialize(schema, input), do: schema |> build_node(:initialize) |> initialize_node(input)

  def validate(%__MODULE__{stored_node: node}, input), do: validate_node(node, input)
  def validate(schema, input), do: schema |> build_node(:stored) |> validate_node(input)

  def parse(schema, input, mode), do: schema |> build_node(mode) |> parse_node(input)

  def parse_node(%PolicyNode{mode: :initialize, schema: schema} = node, nil) do
    case parse_value(node, nil) do
      {:error, _} = error ->
        if Meta.default?(schema.meta),
          do: parse_value(node, Meta.default(schema.meta)),
          else: error

      valid ->
        valid
    end
  end

  def parse_node(%PolicyNode{} = node, input), do: parse_value(node, input)

  defp initialize_node(node, input) do
    case parse_node(node, input) do
      {:ok, initialized} ->
        if preserves?(input, initialized), do: {:ok, initialized}, else: changed_value()

      {:error, _errors} = error ->
        error
    end
  end

  defp validate_node(node, input) do
    case parse_node(node, input) do
      {:ok, ^input} -> :ok
      {:ok, _changed} -> changed_value()
      {:error, _} = error -> error
    end
  end

  defp parse_value(%PolicyNode{schema: schema} = node, input) do
    with {:ok, value} <- parse_type(node, input),
         do: refine(schema, value)
  end

  defp parse_type(%PolicyNode{intersection_nodes: [first | rest]}, input) do
    with {:ok, first_value} <- parse_node(first, input) do
      intersect(rest, first_value, input)
    end
  end

  defp parse_type(%PolicyNode{prepared: prepared} = node, input) do
    Zoi.parse(prepared, apply_defaults(node, input))
  end

  defp intersect(nodes, first, input) do
    Enum.reduce_while(nodes, {:ok, first}, fn node, {:ok, previous} ->
      with {:ok, value} <- parse_node(node, input),
           {:ok, merged} <- merge(previous, value) do
        {:cont, {:ok, merged}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp build_node(schema, mode) do
    required =
      if Meta.default?(schema.meta) and schema.meta.required != false,
        do: true,
        else: schema.meta.required

    case schema do
      %Zoi.Types.Intersection{schemas: [_first | _rest] = schemas} ->
        %PolicyNode{
          schema: schema,
          prepared: nil,
          mode: mode,
          meta: %Meta{required: required},
          field_defaults: [],
          keyword?: false,
          intersection_nodes: Enum.map(schemas, &build_node(&1, mode))
        }

      _other ->
        prepared =
          schema
          |> Map.from_struct()
          |> Map.new(fn
            {:meta, meta} ->
              {:meta, %{meta | default: nil, effects: []}}

            {:empty_values, _} ->
              {:empty_values, []}

            {key, value}
            when key in [:fields, :key_type, :value_type, :inner, :schemas, :unrecognized_keys] ->
              {key, children(value, mode)}

            entry ->
              entry
          end)
          |> then(&struct!(schema.__struct__, &1))

        %PolicyNode{
          schema: schema,
          prepared: prepared,
          mode: mode,
          meta: %Meta{required: required},
          field_defaults: extract_field_defaults(schema, mode),
          keyword?: match?(%Zoi.Types.Keyword{}, schema),
          intersection_nodes: nil
        }
    end
  end

  defp children(%{meta: %Meta{}} = schema, mode), do: build_node(schema, mode)
  defp children(list, mode) when is_list(list), do: Enum.map(list, &children(&1, mode))

  defp children(tuple, mode) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&children(&1, mode)) |> List.to_tuple()

  defp children(map, mode) when is_map(map) and not is_struct(map),
    do: Map.new(map, fn {key, value} -> {key, children(value, mode)} end)

  defp children(value, _mode), do: value

  defp extract_field_defaults(%{fields: fields}, :initialize) when is_list(fields) do
    Enum.flat_map(fields, fn
      {key, %{meta: %Meta{} = meta}} ->
        if meta.required != false and Meta.default?(meta),
          do: [{key, Meta.default(meta)}],
          else: []

      _other ->
        []
    end)
  end

  defp extract_field_defaults(_schema, _mode), do: []

  defp apply_defaults(%PolicyNode{field_defaults: []}, input), do: input

  defp apply_defaults(%PolicyNode{field_defaults: defaults}, input) when is_map(input) do
    put_missing_defaults(defaults, input)
  end

  defp apply_defaults(%PolicyNode{keyword?: true, field_defaults: defaults}, input)
       when is_list(input) do
    if Keyword.keyword?(input),
      do: defaults |> put_missing_defaults(Map.new(input)) |> Map.to_list(),
      else: input
  end

  defp apply_defaults(_node, input), do: input

  defp put_missing_defaults(defaults, map) do
    Enum.reduce(defaults, map, fn {key, default}, acc ->
      if Map.has_key?(acc, key), do: acc, else: Map.put(acc, key, default)
    end)
  end

  defp refine(%{meta: %{effects: []}}, value), do: {:ok, value}

  defp refine(schema, value) do
    Enum.reduce_while(schema.meta.effects, {:ok, value}, fn effect, {:ok, value} ->
      context = %Zoi.Context{
        path: [],
        schema: %{schema | meta: %{schema.meta | effects: [effect]}},
        input: value,
        parsed: value,
        valid?: true
      }

      case Meta.run_effects(context) do
        {:ok, %{parsed: ^value}} -> {:cont, {:ok, value}}
        {:ok, _changed} -> {:halt, changed_value()}
        {:error, context} -> {:halt, {:error, context.errors}}
      end
    end)
  end

  defp merge(left, right) when left === right, do: {:ok, left}

  defp merge(left, right)
       when is_map(left) and not is_struct(left) and is_map(right) and not is_struct(right) do
    Enum.reduce_while(right, {:ok, left}, fn {key, value}, {:ok, acc} ->
      case Map.fetch(acc, key) do
        :error ->
          {:cont, {:ok, Map.put(acc, key, value)}}

        {:ok, previous} ->
          case merge(previous, value) do
            {:ok, merged} ->
              {:cont, {:ok, Map.put(acc, key, merged)}}

            {:error, errors} ->
              {:halt, {:error, Enum.map(errors, &Zoi.Error.prepend_path(&1, [key]))}}
          end
      end
    end)
  end

  defp merge(_left, _right), do: invalid("Intersection branches produced conflicting values")

  defp preserves?(input, output) when is_map(input) and is_map(output) do
    Enum.all?(Map.to_list(input), fn {key, value} ->
      Map.has_key?(output, key) and preserves?(value, Map.fetch!(output, key))
    end)
  end

  defp preserves?([left | rest], [right | tail]),
    do: preserves?(left, right) and preserves?(rest, tail)

  defp preserves?(left, right)
       when is_tuple(left) and is_tuple(right) and tuple_size(left) == tuple_size(right) do
    preserves_tuple?(left, right, 0, tuple_size(left))
  end

  defp preserves?(nil, _output), do: true
  defp preserves?(input, output), do: input === output

  defp preserves_tuple?(_left, _right, size, size), do: true

  defp preserves_tuple?(left, right, index, size) do
    preserves?(elem(left, index), elem(right, index)) and
      preserves_tuple?(left, right, index + 1, size)
  end

  defp invalid(message), do: {:error, [Zoi.Error.custom_error(issue: {message, []})]}

  defp changed_value do
    {:error,
     [
       Zoi.Error.new(
         code: :joi_changed_value,
         message: "Validation cannot change stored values"
       )
     ]}
  end
end
