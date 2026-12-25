defmodule Jido.Joi.Runtime do
  @moduledoc false

  alias Zoi.Types.Meta

  defmodule PolicyNode do
    @moduledoc false
    defstruct [:schema, :mode, :meta]

    @type t() :: %__MODULE__{schema: Zoi.schema(), mode: :initialize | :stored, meta: Zoi.Types.Meta.t()}
  end

  defimpl Zoi.Type, for: Jido.Joi.Runtime.PolicyNode do
    def parse(node, input, _opts) do
      Jido.Joi.Runtime.parse(node.schema, input, node.mode)
    end
  end

  def initialize(schema, input) do
    case parse(schema, input, :initialize) do
      {:ok, initialized} ->
        if preserves?(input, initialized), do: {:ok, initialized}, else: changed_value()

      {:error, _errors} = error ->
        error
    end
  end

  def validate(schema, input) do
    case parse(schema, input, :stored) do
      {:ok, ^input} -> :ok
      {:ok, _changed} -> changed_value()
      {:error, _} = error -> error
    end
  end

  def parse(schema, nil, :initialize) do
    case parse_value(schema, nil, :initialize) do
      {:error, _} = error ->
        if Meta.default?(schema.meta),
          do: parse_value(schema, Meta.default(schema.meta), :initialize),
          else: error

      valid ->
        valid
    end
  end

  def parse(schema, input, mode), do: parse_value(schema, input, mode)

  defp parse_value(schema, input, mode) do
    with {:ok, value} <- parse_type(schema, input, mode),
         do: refine(schema, value)
  end

  defp parse_type(%Zoi.Types.Intersection{schemas: [first | rest]}, input, mode) do
    with {:ok, first} <- parse(first, input, mode) do
      intersect(rest, first, input, mode)
    end
  end

  defp parse_type(schema, input, mode) do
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

    Zoi.parse(prepared, defaults(schema, input, mode))
  end

  defp intersect(schemas, first, input, mode) do
    Enum.reduce_while(schemas, {:ok, first}, fn schema, {:ok, previous} ->
      with {:ok, value} <- parse(schema, input, mode),
           {:ok, merged} <- merge(previous, value) do
        {:cont, {:ok, merged}}
      else
        error -> {:halt, error}
      end
    end)
  end

  defp children(%{meta: %Meta{}} = schema, mode) do
    required =
      if Meta.default?(schema.meta) and schema.meta.required != false,
        do: true,
        else: schema.meta.required

    %PolicyNode{schema: schema, mode: mode, meta: %Meta{required: required}}
  end

  defp children(list, mode) when is_list(list), do: Enum.map(list, &children(&1, mode))

  defp children(tuple, mode) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&children(&1, mode)) |> List.to_tuple()

  defp children(map, mode) when is_map(map) and not is_struct(map),
    do: Map.new(map, fn {key, value} -> {key, children(value, mode)} end)

  defp children(value, _mode), do: value

  defp defaults(%{fields: fields}, input, :initialize)
       when is_list(fields) and is_map(input) do
    Enum.reduce(fields, input, fn {key, child}, acc ->
      if not Map.has_key?(acc, key) and child.meta.required != false and
           Meta.default?(child.meta),
         do: Map.put(acc, key, Meta.default(child.meta)),
         else: acc
    end)
  end

  defp defaults(%Zoi.Types.Keyword{fields: fields} = schema, input, :initialize)
       when is_list(fields) and is_list(input) do
    if Keyword.keyword?(input),
      do: schema |> defaults(Map.new(input), :initialize) |> Map.to_list(),
      else: input
  end

  defp defaults(_schema, input, _mode), do: input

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
          merge_existing(acc, key, previous, value)
      end
    end)
  end

  defp merge(_left, _right), do: invalid("Intersection branches produced conflicting values")

  defp merge_existing(acc, key, previous, value) do
    case merge(previous, value) do
      {:ok, merged} ->
        {:cont, {:ok, Map.put(acc, key, merged)}}

      {:error, errors} ->
        {:halt, {:error, Enum.map(errors, &Zoi.Error.prepend_path(&1, [key]))}}
    end
  end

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
