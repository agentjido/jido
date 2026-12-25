defmodule Jido.Exec.Node.Scope do
  @moduledoc false

  use Runic.Workflow.SingleOutput, batch_parent: false

  alias Jido.Exec.Node.{FlowTarget, Lifecycle}
  alias Jido.Exec.{Runtime, ValueResolver}
  alias Runic.Identity
  alias Runic.Workflow.SingleOutput.Context

  @derive {Inspect, only: [:id, :name, :node_path]}
  @enforce_keys [:id, :name, :hash, :definition, :branches, :handler, :node_path]
  defstruct [:id, :name, :hash, :definition, :branches, :handler, :node_path, :location]

  @type t() :: %__MODULE__{
          id: term(),
          name: term(),
          hash: Identity.t(),
          definition: %{optional(:condition) => term(), optional(:params) => term()},
          branches: [Runic.Workflow.t()],
          handler: Runic.Workflow.t() | nil,
          node_path: [term()],
          location: term()
        }

  @doc false
  @spec new(keyword() | map()) :: t()
  def new(opts) do
    attrs = Map.new(opts)
    struct!(__MODULE__, Map.put(attrs, :hash, Identity.digest(:component_definition, document(attrs))))
  end

  @doc false
  @spec document(map()) :: %{kind: :jido_flow_scope, version: 1, id: String.t()}
  def document(node), do: %{kind: :jido_flow_scope, version: 1, id: inspect(node.id)}

  @impl Runic.Workflow.SingleOutput
  def run(%__MODULE__{} = node, input, %Context{} = context) do
    Lifecycle.run(node, input, context, fn bindings ->
      state = ValueResolver.resolver_state(bindings, context.runtime)

      case ValueResolver.condition(node.definition.condition, state, node.name, :scope) do
        {:ok, true} ->
          run_selected(node, state, context)

        {:ok, false} ->
          {:ok, %{}, []}

        {:error, _error} = error ->
          error
      end
    end)
  end

  defp run_selected(node, state, context) do
    with {:ok, params} <- ValueResolver.resolve(node.definition.params, state) do
      run_branches(node, params, context.runtime)
    end
  end

  defp run_branches(node, params, runtime) do
    run = &FlowTarget.run_prepared(&1, params, runtime, node)
    result = if match?([_], node.branches), do: run.(hd(node.branches)), else: Runtime.first_success(node.branches, run)

    case result do
      {:error, error} when not is_nil(node.handler) ->
        FlowTarget.run_prepared(node.handler, %{"input" => params, "error" => error}, runtime, node)

      result ->
        result
    end
  end
end

defimpl Runic.Identity.Projectable, for: Jido.Exec.Node.Scope do
  def identity_document(node), do: Jido.Exec.Node.Scope.document(node)
end

defimpl Runic.Component, for: Jido.Exec.Node.Scope do
  alias Jido.Exec.Node.{Lifecycle, Scope}

  def connectable?(_node, _other), do: true
  def connect(node, parent, workflow), do: Lifecycle.connect(node, parent, workflow, :scope)
  def hash(node), do: node.hash
  def inputs(_node), do: [bindings: [type: :any, doc: "Scope bindings"]]

  def outputs(_node) do
    [
      value: [type: :any, doc: "Scope result"],
      effects: [type: :any, doc: "Effects of the selected Flow"],
      control: [type: :any, doc: "Scope control result"]
    ]
  end

  def source(node) do
    opts = node |> Map.from_struct() |> Map.delete(:hash) |> Map.to_list()
    quote do: Scope.new(unquote(Macro.escape(opts)))
  end
end
