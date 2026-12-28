defmodule Jido.Exec.Node.CollectionSupport do
  @moduledoc false

  alias Jido.Error

  @spec enumerable(term(), struct(), String.t(), atom()) :: {:ok, list()} | {:error, Exception.t()}
  def enumerable(value, node, message, phase) do
    if Enumerable.impl_for(value) do
      {:ok, Enum.to_list(value)}
    else
      {:error,
       Error.execution_error(message, %{
         node: node.name,
         phase: phase,
         value: value,
         retry: false
       })}
    end
  end

  @spec item_id(term(), non_neg_integer()) :: String.t()
  def item_id(owner_id, index) do
    {owner_id, index}
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  @spec position_error(error, struct(), map()) :: error when error: term()
  def position_error(%{details: details} = error, node, extra) when is_map(details) do
    extra = if Map.has_key?(extra, :item_index), do: Map.put(extra, :item_node_path, node.node_path), else: extra
    error = %{error | details: details |> Map.merge(extra) |> Map.put_new(:node, node.name)}

    case {error, extra} do
      {%Error.ExecutionError{}, %{phase: phase}} -> %{error | phase: phase}
      _ -> error
    end
  end

  def position_error(error, _node, _extra), do: error

  @spec collected_error(term(), map()) :: map()
  def collected_error(error, extra \\ %{}) do
    error
    |> Error.to_map()
    |> Map.update!(:details, fn details -> details |> Map.merge(extra) |> Map.delete(:stacktrace) end)
  end
end
