defmodule Jido.Exec.Node.Subflow do
  @moduledoc false

  use Runic.Workflow.SingleOutput, batch_parent: false

  alias Jido.Exec.Node.{FlowTarget, Lifecycle, Targets}
  alias Jido.Exec.ValueResolver
  alias Runic.Workflow.SingleOutput.Context
  alias Runic.Workflow.SingleOutput.Result, as: SingleOutputResult

  @derive {Inspect, only: [:id, :name, :node_path]}
  @enforce_keys [:id, :name, :hash, :definition, :target_versions, :child_workflow, :node_path]
  defstruct [:id, :name, :hash, :definition, :target_versions, :child_workflow, :node_path, :location]

  @type t :: %__MODULE__{}

  @doc false
  @spec new(keyword()) :: t()
  def new(opts), do: struct!(__MODULE__, FlowTarget.node_attributes(:jido_flow_subflow, opts))

  @impl Runic.Workflow.SingleOutput
  @doc false
  @spec run(t(), term(), Context.t()) :: SingleOutputResult.t()
  def run(%__MODULE__{} = node, input, %Context{} = context) do
    Lifecycle.run(node, input, context, fn bindings ->
      state = ValueResolver.resolver_state(bindings, context.runtime)

      with :ok <- Targets.compatible(node.target_versions) do
        FlowTarget.resolve_body(node, state, context, nil)
      end
    end)
  end
end

defimpl Runic.Identity.Projectable, for: Jido.Exec.Node.Subflow do
  def identity_document(node),
    do: %{kind: :jido_flow_subflow, version: 1, id: inspect(node.id)}
end

defimpl Runic.Component, for: Jido.Exec.Node.Subflow do
  alias Jido.Exec.Node.Lifecycle
  alias Jido.Exec.Node.Subflow

  def connectable?(_node, _other), do: true

  def connect(%Subflow{} = node, parent, workflow), do: Lifecycle.connect(node, parent, workflow, :call)

  defdelegate source(node), to: Jido.Exec.Node.FlowTarget

  def hash(%Subflow{hash: hash}), do: hash
  def inputs(_node), do: [bindings: [type: :any, doc: "Subflow bindings"]]

  def outputs(_node) do
    [
      value: [type: :any, doc: "Subflow value"],
      effects: [type: :any, doc: "Subflow effects"],
      control: [type: :any, doc: "Subflow control result"]
    ]
  end
end
