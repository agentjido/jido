defmodule Jido.OpenWorkflow.Expression do
  @moduledoc false

  alias Jido.OpenWorkflow.JQ

  @doc false
  @spec evaluate(map(), term(), map()) :: {:ok, term()} | {:error, atom()}
  def evaluate(%{"kind" => "jq", "value" => filter}, data, bindings), do: JQ.evaluate(filter, data, bindings)
  def evaluate(%{"kind" => "literal", "value" => value}, _data, _bindings), do: {:ok, value}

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
