defmodule Jido.OpenWorkflow.Expression do
  @moduledoc false

  alias Jido.OpenWorkflow.JQ

  @doc false
  @spec prepare(term(), :template | :expression) :: map()
  def prepare(value, mode \\ :template)

  def prepare(value, mode) when is_binary(value) do
    expression = String.trim(value)

    case expression do
      "${" <> body ->
        if String.ends_with?(body, "}") do
          %{kind: :jq, value: body |> String.slice(0..-2//1) |> String.trim()}
        else
          %{kind: :invalid, value: nil}
        end

      _ when mode == :expression ->
        %{kind: :jq, value: expression}

      _ ->
        %{kind: :literal, value: value}
    end
  end

  def prepare(value, _mode) when is_map(value) do
    %{kind: :object, value: Map.new(value, fn {key, value} -> {key, prepare(value)} end)}
  end

  def prepare(value, _mode) when is_list(value), do: %{kind: :list, value: Enum.map(value, &prepare/1)}
  def prepare(value, _mode), do: %{kind: :literal, value: value}

  @doc false
  @spec evaluate(map(), term(), map()) :: {:ok, term()} | {:error, atom()}
  def evaluate(%{"kind" => "jq", "value" => filter}, data, bindings), do: JQ.evaluate(filter, data, bindings)
  def evaluate(%{"kind" => "literal", "value" => value}, _data, _bindings), do: {:ok, value}
  def evaluate(%{"kind" => "invalid"}, _data, _bindings), do: {:error, :invalid_expression}

  def evaluate(%{"kind" => "object", "value" => fields}, data, bindings) do
    Enum.reduce_while(Enum.sort(fields), {:ok, %{}}, fn {key, expression}, {:ok, result} ->
      case evaluate(expression, data, bindings) do
        {:ok, value} -> {:cont, {:ok, Map.put(result, key, value)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  def evaluate(%{"kind" => "list", "value" => items}, data, bindings) do
    items
    |> Enum.reduce_while({:ok, []}, fn expression, {:ok, result} ->
      case evaluate(expression, data, bindings) do
        {:ok, value} -> {:cont, {:ok, [value | result]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, values} -> {:ok, Enum.reverse(values)}
      error -> error
    end
  end
end
