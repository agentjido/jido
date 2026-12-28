defmodule Jido.Exec.Node.Reduce do
  @moduledoc false

  use Runic.Workflow.SingleOutput, batch_parent: false

  alias Jido.Error
  alias Jido.Exec.Node.{CollectionSupport, FlowTarget, Lifecycle, Targets}
  alias Jido.Exec.ValueResolver
  alias Runic.Workflow.SingleOutput.{Context, Result}

  @derive {Inspect, only: [:id, :name, :node_path]}
  @enforce_keys [:id, :name, :hash, :definition, :target_versions, :node_path]
  defstruct [:id, :name, :hash, :definition, :target_versions, :node_path, :location, :child_workflow]

  @type t :: %__MODULE__{}

  @doc false
  @spec new(keyword()) :: t()
  def new(opts), do: struct!(__MODULE__, FlowTarget.node_attributes(:jido_flow_reduce, opts))

  @impl Runic.Workflow.SingleOutput
  @doc false
  @spec run(t(), term(), Context.t()) :: Result.t()
  def run(%__MODULE__{} = node, input, %Context{} = context) do
    Lifecycle.run(node, input, context, fn bindings ->
      state = ValueResolver.resolver_state(bindings, context.runtime)

      with :ok <- Targets.compatible(node.target_versions),
           {:ok, collection} <- ValueResolver.resolve(node.definition.collection, state),
           {:ok, items} <-
             CollectionSupport.enumerable(collection, node, "Reduce collection is not enumerable", :reduce_collection),
           {:ok, initial} <- ValueResolver.resolve(node.definition.initial, state),
           :ok <- validate_initial(initial, node) do
        reduce_items(items, initial, state, node, context)
      end
    end)
  end

  defp reduce_items(items, initial, state, node, context) do
    items
    |> Enum.reduce_while({initial, [], 0}, fn item, {accumulator, reversed, index} ->
      case run_item(item, index, accumulator, state, node, context) do
        {:ok, value, effects} -> {:cont, {value, Enum.reverse(effects, reversed), index + 1}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {value, reversed, _count} -> {:ok, value, Enum.reverse(reversed)}
      {:error, _} = error -> error
    end
  end

  defp run_item(item, index, accumulator, state, node, context) do
    item_id = CollectionSupport.item_id(node.id, index)

    resolver =
      Map.merge(state, %{
        item: item,
        item_index: index,
        item_id: item_id,
        accumulator: accumulator
      })

    case FlowTarget.resolve_body(node, resolver, context, index) do
      {:ok, _, _} = success ->
        success

      {:error, %{details: %{item_index: _, item_id: _, item_node_path: [_ | _]}}} = nested
      when not is_nil(node.child_workflow) ->
        nested

      {:error, error} ->
        {:error, CollectionSupport.position_error(error, node, %{item_index: index, item_id: item_id})}
    end
  end

  defp validate_initial(value, _node)
       when is_map(value) and not is_struct(value),
       do: :ok

  defp validate_initial(%Jido.Action.Output{}, _node), do: :ok

  defp validate_initial(value, node) do
    {:error,
     Error.execution_error("reduce initial value must be a map or Jido.Action.Output", %{
       node: node.name,
       phase: :reduce_initial,
       value: value,
       retry: false
     })}
  end
end

defimpl Runic.Identity.Projectable, for: Jido.Exec.Node.Reduce do
  def identity_document(node),
    do: %{kind: :jido_flow_reduce, version: 1, id: inspect(node.id)}
end

defimpl Runic.Component, for: Jido.Exec.Node.Reduce do
  alias Jido.Exec.Node.Lifecycle
  alias Jido.Exec.Node.Reduce

  def connectable?(_node, _other), do: true

  def connect(%Reduce{} = node, parent, workflow), do: Lifecycle.connect(node, parent, workflow, :reduce)

  defdelegate source(node), to: Jido.Exec.Node.FlowTarget

  def hash(%Reduce{hash: hash}), do: hash
  def inputs(_node), do: [bindings: [type: :any, doc: "Reduce bindings"]]

  def outputs(_node) do
    [
      value: [type: :any, doc: "Final Reduce accumulator"],
      effects: [type: :any, doc: "Ordered Reduce effects"],
      control: [type: :any, doc: "Reduce control result"]
    ]
  end
end
