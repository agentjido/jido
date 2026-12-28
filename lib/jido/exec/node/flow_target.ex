defmodule Jido.Exec.Node.FlowTarget do
  @moduledoc false

  alias Jido.Error
  alias Jido.Exec.{ActionBoundary, Compiler, Runtime, ValueResolver}
  alias Jido.Exec.Node.Targets
  alias Jido.Instruction
  alias Runic.Workflow

  # Keep construction and Runic log reconstruction on the same set of fields.
  @node_options [:id, :name, :definition, :target_versions, :child_workflow, :location, :node_path]

  @doc false
  @spec node_attributes(atom(), keyword()) :: map()
  def node_attributes(kind, opts) do
    opts = Keyword.validate!(opts, @node_options)
    id = Keyword.fetch!(opts, :id)
    name = Keyword.fetch!(opts, :name)
    definition = Keyword.fetch!(opts, :definition)
    document = %{kind: kind, version: 1, id: inspect(id)}

    %{
      id: id,
      name: name,
      hash: Runic.Identity.digest(:component_definition, document),
      definition: definition,
      target_versions: Keyword.get_lazy(opts, :target_versions, fn -> Targets.versions(definition) end),
      child_workflow: child_workflow(kind, opts),
      location: Keyword.get(opts, :location),
      node_path: Keyword.get(opts, :node_path, [name])
    }
  end

  defp child_workflow(:jido_flow_subflow, opts), do: Keyword.fetch!(opts, :child_workflow)
  defp child_workflow(_loop, opts), do: Keyword.get(opts, :child_workflow)

  @doc false
  @spec source(struct()) :: Macro.t()
  def source(%module{} = node) do
    opts = for key <- @node_options, do: {key, Map.fetch!(node, key)}
    quote do: unquote(module).new(unquote(Macro.escape(opts)))
  end

  @doc false
  @spec resolve_body(struct(), map(), Runic.Workflow.SingleOutput.Context.t(), term()) ::
          {:ok, term(), [term()]} | {:error, term()}
  def resolve_body(node, resolver, context, index) do
    with {:ok, params} <- ValueResolver.resolve(node.definition.call.params, resolver) do
      call_body(node, params, context, index)
    end
  end

  @doc false
  @spec call_body(struct(), term(), Runic.Workflow.SingleOutput.Context.t(), term()) ::
          {:ok, term(), [term()]} | {:error, term()}
  def call_body(%{definition: %{call: %{kind: :flow} = call}} = node, params, context, _index) do
    with {:ok, instruction} <- Instruction.resolve(call.target, params) do
      run(instruction, context.runtime, node, node.child_workflow)
    end
  end

  def call_body(node, params, context, index),
    do: ActionBoundary.call(node.definition.call, params, node, context, {node.definition.kind, index})

  @doc false
  @spec run(Instruction.t(), map(), struct(), Workflow.t() | nil) ::
          {:ok, term(), [term()]} | {:error, Exception.t()}
  def run(%Instruction{} = instruction, runtime, node, workflow \\ nil) do
    with {:ok, workflow} <- workflow(instruction, workflow) do
      run_context = instruction.context |> Runtime.caller_context() |> Map.merge(runtime)
      run_prepared(workflow, instruction.params, run_context, node)
    end
  end

  @doc false
  @spec run_prepared(Workflow.t(), term(), map(), struct()) :: {:ok, term(), [term()]} | {:error, term()}
  def run_prepared(workflow, params, run_context, node) do
    with :ok <- reject_wait(workflow, node) do
      execute(workflow, params, run_context, node)
    end
  end

  defp workflow(_instruction, %Workflow{} = workflow), do: {:ok, workflow}
  defp workflow(instruction, nil), do: Compiler.compile(%{instruction | context: %{}}, [])

  defp execute(workflow, params, run_context, node) do
    result =
      Runtime.with_quiet_failure_logging(fn ->
        Runtime.execute(workflow, params, run_context, false)
      end)

    case result do
      {:ok, value} ->
        {:ok, value, []}

      {:ok, value, effects} ->
        {:ok, value, effects}

      {:handoff, _instruction, _effects} ->
        nested_handoff(node)

      {:error, %{details: details} = error}
      when is_map(details) and is_map_key(run_context, :__jido_exec_policy__) ->
        # The child already used the immediate caller's retry policy.
        {:error, %{error | details: Map.put(details, :retry, false)}}

      {:error, error} ->
        {:error, error}
    end
  end

  defp reject_wait(workflow, node) do
    if Enum.any?(Multigraph.vertices(workflow.graph), &is_struct(&1, Jido.Exec.Node.Wait)) do
      {:error,
       Error.config_error("a nested Flow cannot suspend inside an authored component", %{
         node: node.name,
         reason: :nested_wait
       })}
    else
      :ok
    end
  end

  defp nested_handoff(node) do
    {:error,
     Error.config_error("handoff must finish the root Flow", %{
       node: node.name,
       reason: :nested_handoff
     })}
  end
end
