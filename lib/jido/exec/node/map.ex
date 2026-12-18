defmodule Jido.Exec.Node.Map do
  @moduledoc false

  use Runic.Workflow.SingleOutput, batch_parent: false

  alias Jido.Exec.{ActionBoundary, ValueResolver}
  alias Jido.Exec.Node.{Collection, CollectionSupport, Lifecycle, Targets}
  alias Jido.Exec.Result, as: ExecResult
  alias Runic.Identity
  alias Runic.Workflow.SingleOutput.{Context, Result}

  @derive {Inspect, only: [:id, :name, :node_path]}
  @enforce_keys [:id, :name, :hash, :definition, :target_versions, :node_path]
  defstruct [:id, :name, :hash, :definition, :target_versions, :node_path, :location]

  @type t :: %__MODULE__{}

  @doc false
  @spec new(keyword()) :: t()
  def new(opts) do
    opts =
      Keyword.validate!(opts, [
        :id,
        :name,
        :definition,
        :location,
        :node_path,
        :target_versions
      ])

    id = Keyword.fetch!(opts, :id)
    name = Keyword.fetch!(opts, :name)
    definition = Keyword.fetch!(opts, :definition)

    %__MODULE__{
      id: id,
      name: name,
      hash:
        Identity.digest(:component_definition, %{
          kind: :jido_flow_map,
          version: 1,
          id: inspect(id)
        }),
      definition: definition,
      target_versions: Keyword.get_lazy(opts, :target_versions, fn -> Targets.versions(definition) end),
      location: Keyword.get(opts, :location),
      node_path: Keyword.get(opts, :node_path, [name])
    }
  end

  @impl Runic.Workflow.SingleOutput
  @doc false
  @spec run(t(), term(), Context.t()) :: Result.t()
  def run(%__MODULE__{} = node, input, %Context{} = context) do
    Lifecycle.run(node, input, context, fn bindings ->
      state = ValueResolver.resolver_state(bindings, context.runtime)

      with :ok <- Targets.compatible(node.target_versions),
           {:ok, collection} <- ValueResolver.resolve(node.definition.collection, state),
           {:ok, items} <-
             CollectionSupport.enumerable(collection, node, "Map collection is not enumerable", :map_collection) do
        map_items(items, node, state, context)
      end
    end)
  end

  defp map_items(items, node, state, context) do
    # Resolve in the caller as the stream admits each item. Capturing
    # state in the task would copy the entire collection for every item.
    worker = %{node | definition: Map.delete(node.definition, :collection)}

    items
    |> Stream.with_index()
    |> Stream.map(fn {item, index} -> prepare_item(item, index, state, node) end)
    |> Collection.run(node.definition.on_error, &run_item(&1, worker, context))
    |> Enum.map(fn
      {:task_exit, {_params, index, item_id}, reason} ->
        error = ExecResult.normalize({:task_crashed, reason})
        {:error, CollectionSupport.position_error(error, node, %{item_index: index, item_id: item_id})}

      outcome ->
        outcome
    end)
    |> map_result(node.definition.on_error, node.definition.call.target, node)
  end

  defp prepare_item(item, index, state, node) do
    item_id = CollectionSupport.item_id(node.id, index)
    resolver = Map.merge(state, %{item: item, item_index: index, item_id: item_id})
    {ValueResolver.resolve(node.definition.call.params, resolver), index, item_id}
  end

  defp run_item({{:error, error}, index, item_id}, _node, _context),
    do: {:reference_error, error, index, item_id}

  defp run_item({{:ok, params}, index, item_id}, node, context) do
    case ActionBoundary.call(node.definition.call, params, node, context, {:map, index}) do
      {:ok, value, effects} ->
        {:ok, value, effects}

      {:error, error} ->
        {:error, CollectionSupport.position_error(error, node, %{item_index: index, item_id: item_id})}
    end
  end

  defp map_result(outcomes, :fail_fast, _target, node) do
    case Enum.find(outcomes, &(elem(&1, 0) != :ok)) do
      {:error, error} ->
        {:error, error}

      {:reference_error, error, index, item_id} ->
        {:error, CollectionSupport.position_error(error, node, %{item_index: index, item_id: item_id})}

      nil ->
        values = Enum.map(outcomes, fn {:ok, value, _effects} -> value end)
        effects = Enum.flat_map(outcomes, fn {:ok, _value, effects} -> effects end)
        {:ok, values, effects}
    end
  end

  defp map_result(outcomes, :collect_errors, target, node) do
    {values, effect_groups} =
      Enum.map_reduce(outcomes, [], fn
        {:ok, value, effects}, groups ->
          {%{status: :ok, value: value}, [effects | groups]}

        {:reference_error, error, _index, _item_id}, groups ->
          {%{status: :error, error: CollectionSupport.collected_error(error)}, groups}

        {:error, error}, groups ->
          collected = CollectionSupport.collected_error(error, %{target: target, node: node.name})
          {%{status: :error, error: collected}, groups}
      end)

    {:ok, values, effect_groups |> Enum.reverse() |> Enum.concat()}
  end
end

defimpl Runic.Identity.Projectable, for: Jido.Exec.Node.Map do
  def identity_document(node),
    do: %{kind: :jido_flow_map, version: 1, id: inspect(node.id)}
end

defimpl Runic.Component, for: Jido.Exec.Node.Map do
  alias Jido.Exec.Node.Lifecycle
  alias Jido.Exec.Node.Map

  def connectable?(_node, _other), do: true

  def connect(%Map{} = node, parent, workflow), do: Lifecycle.connect(node, parent, workflow, :map)

  def source(%Map{} = node) do
    quote do
      Jido.Exec.Node.Map.new(
        id: unquote(Macro.escape(node.id)),
        name: unquote(node.name),
        definition: unquote(Macro.escape(node.definition)),
        target_versions: unquote(Macro.escape(node.target_versions)),
        location: unquote(Macro.escape(node.location)),
        node_path: unquote(Macro.escape(node.node_path))
      )
    end
  end

  def hash(%Map{hash: hash}), do: hash
  def inputs(_node), do: [bindings: [type: :any, doc: "Map bindings"]]

  def outputs(_node) do
    [
      value: [type: :any, doc: "Ordered Map results"],
      effects: [type: :any, doc: "Ordered Map effects"],
      control: [type: :any, doc: "Map control result"]
    ]
  end
end
