defmodule Jido.Exec.Compiler do
  @moduledoc false

  alias Jido.Error

  alias Jido.Exec.Node.{
    Action,
    Choice,
    Handoff,
    Input,
    Invoke,
    Iterate,
    Output,
    Parallel,
    Reduce,
    Scope,
    Subflow,
    Wait
  }

  alias Jido.Exec.Node.Map, as: MapNode
  alias Jido.Flow
  alias Jido.Flow.{Component, Identity, Preparation, Ref, Value}
  alias Jido.Flow.DSL.SourceMap
  alias Jido.Instruction
  alias Runic.Workflow

  @doc false
  @spec compile(term(), keyword()) :: {:ok, Workflow.t()} | {:error, Exception.t()}
  def compile(target, opts \\ []) do
    with {:ok, workflow, _parallel?} <- compile_for_run(target, opts), do: {:ok, workflow}
  end

  @doc false
  @spec compile_for_run(term(), keyword()) ::
          {:ok, Workflow.t(), boolean()} | {:error, Exception.t()}
  def compile_for_run(target, opts) do
    with {:ok, opts} <- validate_options(opts),
         {:ok, instruction} <- Instruction.resolve(target),
         :ok <- Instruction.validate_resolved(instruction),
         validator = if(instruction.kind == :flow, do: instruction.target),
         {:ok, instruction} <- Jido.Exec.Runtime.flow_instruction(instruction),
         {:ok, flow} <- Preparation.from_instruction(instruction),
         sources = source_map(opts, instruction.target),
         {:ok, flow, analysis, children} <- prepare_flow(flow, sources, validator) do
      compiled_children = compile_children(analysis, children, %{})
      workflow = compile_flow(flow, analysis, compiled_children, sources, validator)
      {:ok, workflow, parallel?(analysis.levels)}
    else
      {:error, error} -> {:error, normalize_compile_error(error)}
    end
  rescue
    error -> {:error, normalize_compile_error(error)}
  end

  defp normalize_compile_error(%mod{} = error)
       when mod in [
              Error.ValidationError,
              Error.ExecutionError,
              Error.RoutingError,
              Error.TimeoutError,
              Error.InternalError,
              Error.Invalid,
              Error.Execution,
              Error.Routing,
              Error.Timeout,
              Error.Internal,
              Error.Internal.UnknownError
            ],
       do: error

  defp normalize_compile_error(exception) when is_exception(exception) do
    Error.config_error("Exec compilation failed", %{
      exception: exception.__struct__,
      reason: Exception.message(exception)
    })
  end

  defp normalize_compile_error(reason) do
    Error.config_error("Exec compilation failed", %{reason: reason})
  end

  # A DAG is a chain if each longest-path level contains exactly one node.
  defp parallel?(levels) do
    distinct_levels = levels |> Map.values() |> MapSet.new()
    map_size(levels) > MapSet.size(distinct_levels)
  end

  @doc false
  @spec compile!(term(), keyword()) :: Workflow.t() | no_return()
  def compile!(target, opts \\ []) do
    case compile(target, opts) do
      {:ok, workflow} -> workflow
      {:error, error} when is_exception(error) -> raise error
      {:error, reason} -> raise Error.config_error("Exec compilation failed", %{reason: reason})
    end
  end

  defp prepare_flow(flow, sources, validator) do
    stack = if is_atom(validator) and not is_nil(validator), do: [validator], else: []

    case Preparation.prepare(flow, stack, %{}) do
      {:ok, attrs, analysis, children} -> {:ok, struct!(Flow, attrs), analysis, children}
      {:error, error} -> {:error, SourceMap.attach_error(error, sources)}
    end
  end

  defp compile_flow(flow, analysis, children, source_map, validator) do
    digest = Identity.semantic_digest(flow, analysis.ordered)
    output_name = "__jido_output__/#{flow.name}/#{binary_part(digest, 0, 12)}"

    input =
      Input.new(
        id: {:flow_input, digest},
        name: "__jido_input__/#{flow.name}",
        validator: validator,
        location: Map.get(source_map, [:input])
      )

    workflow =
      Workflow.new(
        name: flow.name,
        output_ports: [result: [type: :any, from: output_name]]
      )
      |> Workflow.add(input)

    workflow =
      Enum.reduce(analysis.ordered, workflow, fn {name, definition}, current ->
        node =
          runtime_component(
            definition,
            [
              id: {:flow, digest, name},
              name: name,
              location: Map.get(source_map, [:components, name]),
              node_path: [name]
            ],
            analysis.terminals == [name] and match?(%Ref{source: :result, component: ^name, path: []}, flow.output),
            children
          )

        Workflow.add(current, node,
          connections: component_connections(input.name, Map.fetch!(analysis.dependency_info, name)),
          input_mode: :all
        )
      end)

    output =
      Output.new(
        id: {:flow_output, digest},
        name: output_name,
        output: flow.output,
        effect_order: Enum.map(analysis.ordered, &elem(&1, 0)),
        validator: validator,
        location: Map.get(source_map, [:output])
      )

    connections = output_connections(input.name, Value.result_refs(flow.output), analysis.terminals)

    Workflow.add(workflow, output, connections: connections, input_mode: :all)
  end

  defp runtime_component(%{kind: :wait, options: options}, opts, _terminal?, _children),
    do: Wait.new(opts ++ [options: options])

  defp runtime_component(
         %{kind: :call, call: %{kind: :action} = call},
         opts,
         _terminal?,
         _children
       ),
       do: Action.new(opts ++ [call: call])

  defp runtime_component(%{kind: :choice} = definition, opts, _terminal?, _children),
    do: Choice.new(opts ++ [definition: definition])

  defp runtime_component(%{kind: :parallel} = definition, opts, _terminal?, _children),
    do: Parallel.new(opts ++ [definition: definition])

  defp runtime_component(%{kind: :scope} = definition, opts, _terminal?, children) do
    branches = Enum.map(definition.branches, &Map.fetch!(children, &1))
    handler = definition.on_failure && Map.fetch!(children, definition.on_failure)
    Scope.new(opts ++ [definition: Map.take(definition, [:condition, :params]), branches: branches, handler: handler])
  end

  defp runtime_component(%{kind: :map} = definition, opts, _terminal?, _children),
    do: MapNode.new(opts ++ [definition: definition])

  defp runtime_component(
         %{kind: :reduce, call: %{kind: :flow, target: target}} = definition,
         opts,
         _terminal?,
         children
       ),
       do: Reduce.new(opts ++ [definition: definition, child_workflow: Map.fetch!(children, target)])

  defp runtime_component(%{kind: :reduce} = definition, opts, _terminal?, _children),
    do: Reduce.new(opts ++ [definition: definition])

  defp runtime_component(
         %{kind: :iterate, call: %{kind: :flow, target: target}} = definition,
         opts,
         _terminal?,
         children
       ),
       do: Iterate.new(opts ++ [definition: definition, child_workflow: Map.fetch!(children, target)])

  defp runtime_component(%{kind: :iterate} = definition, opts, _terminal?, _children),
    do: Iterate.new(opts ++ [definition: definition])

  defp runtime_component(%{kind: :invoke} = definition, opts, terminal?, _children),
    do: Invoke.new(opts ++ [definition: definition, terminal?: terminal?])

  defp runtime_component(%{kind: :handoff} = definition, opts, _terminal?, _children),
    do: Handoff.new(opts ++ [definition: definition])

  defp runtime_component(
         %{kind: :call, call: %{kind: :flow, target: target}} = definition,
         opts,
         _terminal?,
         children
       ) do
    Subflow.new(
      opts ++
        [
          definition: definition,
          child_workflow: Map.fetch!(children, target)
        ]
    )
  end

  defp runtime_component(definition, opts, _terminal?, _children) do
    raise Error.config_error("Flow component is not supported by Exec", %{
            component: Keyword.fetch!(opts, :name),
            kind: Map.get(definition, :kind),
            reason: :unsupported_component
          })
  end

  defp compile_children(analysis, prepared, compiled) do
    for {_name, component} <- analysis.ordered,
        target <- Component.flow_targets(component),
        reduce: compiled do
      acc -> compile_child(target, prepared, acc)
    end
  end

  defp compile_child(target, _prepared, compiled) when is_map_key(compiled, target), do: compiled

  defp compile_child(target, prepared, compiled) do
    {attrs, analysis} = Map.fetch!(prepared, target)
    reject_child_wait!(analysis)
    compiled = compile_children(analysis, prepared, compiled)
    flow = struct!(Flow, attrs)
    validator = if is_atom(target), do: target, else: flow
    child = compile_flow(flow, analysis, compiled, module_source_map(target), validator)
    Map.put(compiled, target, child)
  end

  defp reject_child_wait!(analysis) do
    case Enum.find(analysis.ordered, fn {_name, definition} -> definition.kind == :wait end) do
      nil ->
        :ok

      {name, _definition} ->
        raise Error.config_error("a nested Flow cannot suspend inside an authored component", %{
                node: name,
                reason: :nested_wait
              })
    end
  end

  defp component_connections(input, %{needs: needs, references: references}) do
    needs = needs -- references

    [[from: {input, :input}, to: :bindings, target_path: [:input]]] ++
      Enum.map(references, fn dependency ->
        [
          from: {dependency, :value},
          to: :bindings,
          target_path: [:results, dependency]
        ]
      end) ++
      Enum.map(needs, fn dependency ->
        [
          from: {dependency, :control},
          to: :bindings,
          target_path: [:needs, dependency]
        ]
      end)
  end

  # Every component is a terminal or has one downstream, so the terminals hold
  # the Output node until all components finish. The Output node reads effects
  # from the component facts, which keeps this join as narrow as the Flow's end.
  defp output_connections(input, result_sources, control_sources) do
    input_connection = [from: {input, :input}, to: :bindings, target_path: [:input]]

    result_connections =
      result_sources
      |> Enum.uniq()
      |> Enum.map(fn source ->
        [from: {source, :value}, to: :bindings, target_path: [:results, source]]
      end)

    control_connections =
      Enum.map(control_sources, fn source ->
        [from: {source, :control}, to: :bindings, target_path: [:controls, source]]
      end)

    [input_connection | result_connections ++ control_connections]
  end

  defp validate_options(opts) when is_list(opts) do
    if Keyword.keyword?(opts) do
      case Keyword.keys(opts) -- [:source_map] do
        [] -> {:ok, opts}
        unknown -> {:error, Error.config_error("unknown compile options", %{options: unknown})}
      end
    else
      {:error, Error.config_error("compile options must be a keyword list")}
    end
  end

  defp validate_options(_opts),
    do: {:error, Error.config_error("compile options must be a keyword list")}

  defp source_map(opts, target),
    do: Keyword.get_lazy(opts, :source_map, fn -> module_source_map(target) end)

  defp module_source_map(module) when is_atom(module) do
    if function_exported?(module, :__jido_flow_source_map__, 0),
      do: module.__jido_flow_source_map__(),
      else: %{}
  end

  defp module_source_map(_target), do: %{}
end
