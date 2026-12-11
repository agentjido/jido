defmodule Jido.Exec.Node.Output do
  @moduledoc false

  @behaviour Runic.Workflow.SingleOutput

  alias Jido.Exec.{Fact, Validation, ValueResolver}
  alias Jido.Flow.Ref
  alias Runic.Identity
  alias Runic.Workflow
  alias Runic.Workflow.SingleOutput.{Context, Result}

  @enforce_keys [:id, :name, :hash, :output, :effect_order]
  defstruct [:id, :name, :hash, :output, :effect_order, :validator, :location]

  @type t :: %__MODULE__{}

  @doc false
  @spec __runic_single_output__() :: true
  def __runic_single_output__, do: true

  @doc false
  @spec __runic_batch_parent__() :: false
  def __runic_batch_parent__, do: false

  @doc false
  @spec new(keyword()) :: t()
  def new(opts) do
    opts = Keyword.validate!(opts, [:id, :name, :output, :effect_order, :validator, :location])
    id = Keyword.fetch!(opts, :id)

    %__MODULE__{
      id: id,
      name: Keyword.fetch!(opts, :name),
      hash:
        Identity.digest(:component_definition, %{
          kind: :jido_flow_output,
          version: 1,
          id: inspect(id)
        }),
      output: Keyword.fetch!(opts, :output),
      effect_order: Keyword.fetch!(opts, :effect_order),
      validator: Keyword.get(opts, :validator),
      location: Keyword.get(opts, :location)
    }
  end

  @impl Runic.Workflow.SingleOutput
  @doc false
  @spec run(t(), term(), Context.t()) :: Result.t()
  def run(%__MODULE__{} = node, input, %Context{} = context) do
    bindings = Fact.unwrap(input)

    controls = Map.get(bindings, :controls, %{})
    handoff? = :handoff in Map.values(controls)

    with {:ok, output} <-
           ValueResolver.resolve(
             node.output,
             ValueResolver.resolver_state(bindings, context.runtime)
           ),
         {:ok, output} <- validate_output(node, output, handoff?, controls) do
      effects = ordered_effects(bindings, context.meta, node.effect_order)
      metadata = %{jido: %{effects: effects} |> maybe_control(handoff?)}
      Fact.result(input, context, Fact.localize(output), metadata)
    else
      {:error, error} ->
        Result.failure(Validation.attach_source(error, node.location, %{phase: :flow_output}))
    end
  end

  defp validate_output(
         %{output: %Ref{source: :result, component: name, path: []}},
         %Jido.Instruction{} = instruction,
         true,
         controls
       )
       when controls == %{name => :handoff},
       do: {:ok, instruction}

  defp validate_output(_node, _output, true, _controls) do
    {:error,
     Jido.Error.config_error("the Flow must return the complete handoff result", %{
       reason: :nested_handoff
     })}
  end

  defp validate_output(node, output, false, _controls), do: Validation.output(node.validator, output)

  @doc false
  @spec effects(t(), Workflow.t(), Workflow.Fact.t()) :: [term()]
  def effects(%__MODULE__{effect_order: order}, %Workflow{} = workflow, input) do
    Enum.flat_map(order, fn name ->
      workflow
      |> Workflow.productions(name)
      |> same_run(workflow, input)
      |> Enum.flat_map(&(get_in(&1.meta, [:jido, :effects]) || []))
    end)
  end

  # A workflow that has run more than once holds one fact per run.
  defp same_run([_fact, _other | _] = facts, workflow, input) do
    root = Workflow.root_ancestor_hash(workflow, input)
    Enum.filter(facts, &(Workflow.root_ancestor_hash(workflow, &1) == root))
  end

  defp same_run(facts, _workflow, _input), do: facts

  # A workflow saved before effects moved to fact metadata joins them as
  # bindings. Remove this clause when no such durable execution can resume.
  defp ordered_effects(%{effects: effects}, _prepared, order),
    do: Enum.flat_map(order, &Map.get(effects, &1, []))

  defp ordered_effects(_bindings, prepared, _order), do: Map.get(prepared, :effects, [])

  defp maybe_control(metadata, true), do: Map.put(metadata, :control, :handoff)
  defp maybe_control(metadata, false), do: metadata
end

defimpl Runic.Identity.Projectable, for: Jido.Exec.Node.Output do
  def identity_document(node), do: %{kind: :jido_flow_output, version: 1, id: inspect(node.id)}
end

defimpl Runic.Workflow.Invokable, for: Jido.Exec.Node.Output do
  alias Runic.Workflow
  alias Runic.Workflow.{CausalContext, HookRunner, Runnable, SingleOutput}

  def match_or_execute(_node), do: :execute

  # The effects travel in the prepared context, so `run/3` needs no graph.
  def prepare(node, workflow, fact) do
    with {:ok, %Runnable{context: context} = runnable} <- SingleOutput.prepare(node, workflow, fact) do
      prepared = Map.put(context.meta_context, :effects, Jido.Exec.Node.Output.effects(node, workflow, fact))
      {:ok, %{runnable | context: %{context | meta_context: prepared}}}
    end
  end

  def invoke(node, workflow, fact) do
    {:ok, runnable} = prepare(node, workflow, fact)
    Workflow.apply_runnable(workflow, execute(node, runnable))
  end

  def execute(node, %Runnable{input_fact: fact, context: context} = runnable) do
    case HookRunner.run_before(context, node, fact) do
      {:ok, before_fns} ->
        after_context = CausalContext.with_hooks(context, {[], CausalContext.after_hooks(context)})
        executed = SingleOutput.execute(node, %{runnable | context: after_context})
        executed = %{executed | context: context}

        if executed.status == :completed,
          do: %{executed | hook_apply_fns: before_fns ++ executed.hook_apply_fns},
          else: executed

      {:error, reason} ->
        Runnable.fail(
          runnable,
          Jido.Exec.Validation.attach_source(reason, node.location, %{phase: :flow_output})
        )
    end
  end
end

defimpl Runic.Component, for: Jido.Exec.Node.Output do
  alias Jido.Exec.Node.Output
  alias Runic.Workflow

  def connectable?(_node, _other), do: true

  def connect(%Output{} = node, parents, workflow) when is_list(parents) do
    join = parents |> Enum.map(& &1.hash) |> Workflow.Join.new()
    workflow = Enum.reduce(parents, workflow, &Workflow.add_step(&2, &1, join))
    connect(node, join, workflow)
  end

  def connect(%Output{} = node, parent, workflow) do
    workflow
    |> Workflow.add_step(parent, node)
    |> Map.put(:output_ports, result: [type: :any, from: node.name])
    |> Workflow.draw_connection(node, node, :component_of, properties: %{kind: :flow_output})
    |> Workflow.register_component(node)
  end

  def source(%Output{} = node) do
    quote do
      Jido.Exec.Node.Output.new(
        id: unquote(Macro.escape(node.id)),
        name: unquote(node.name),
        output: unquote(Macro.escape(node.output)),
        effect_order: unquote(Macro.escape(node.effect_order)),
        validator: unquote(Macro.escape(node.validator)),
        location: unquote(Macro.escape(node.location))
      )
    end
  end

  def hash(%Output{hash: hash}), do: hash
  def inputs(_node), do: [bindings: [type: :any, doc: "Flow output bindings"]]
  def outputs(_node), do: [result: [type: :any, doc: "Flow output"]]
end
