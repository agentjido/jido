defmodule Jido.Exec.Node.Iterate do
  @moduledoc false

  use Runic.Workflow.SingleOutput, batch_parent: false

  alias Jido.Action.Validation, as: ActionValidation
  alias Jido.Error
  alias Jido.Exec.Node.{CollectionSupport, FlowTarget, Lifecycle, Targets}
  alias Jido.Exec.ValueResolver
  alias Runic.Workflow.SingleOutput.{Context, Result}

  @derive {Inspect, only: [:id, :name, :node_path]}
  @enforce_keys [:id, :name, :hash, :definition, :target_versions, :node_path]
  defstruct [:id, :name, :hash, :definition, :target_versions, :child_workflow, :node_path, :location]

  @type t :: %__MODULE__{}

  @doc false
  @spec new(keyword()) :: t()
  def new(opts), do: struct!(__MODULE__, FlowTarget.node_attributes(:jido_flow_iterate, opts))

  @impl Runic.Workflow.SingleOutput
  @doc false
  @spec run(t(), term(), Context.t()) :: Result.t()
  def run(%__MODULE__{} = node, input, %Context{} = context) do
    Lifecycle.run(node, input, context, fn bindings ->
      resolver = ValueResolver.resolver_state(bindings, context.runtime)

      with :ok <- Targets.compatible(node.target_versions),
           {:ok, initial} <- ValueResolver.resolve(node.definition.state.initial, resolver),
           {:ok, initial} <- validate_state(node, initial, :iterate_state_initial, 0) do
        start = Map.merge(resolver, %{iterate_state: initial, iteration_index: 0, body_result: nil})
        iterate(node, context, start, [])
      end
    end)
  end

  defp iterate(node, context, resolver, reversed_effects) do
    with {:ok, complete?} <- complete?(node, resolver) do
      cond do
        complete? ->
          value = %{
            kind: :jido_flow_iterate_result,
            iterations: resolver.iteration_index,
            state: resolver.iterate_state,
            output: resolver.body_result
          }

          {:ok, value, Enum.reverse(reversed_effects)}

        resolver.iteration_index >= node.definition.max_iterations ->
          exhausted(node, resolver.iterate_state, resolver.iteration_index)

        true ->
          run_iteration(node, context, resolver, reversed_effects)
      end
    end
  end

  defp run_iteration(node, context, resolver, reversed_effects) do
    index = resolver.iteration_index

    with {:ok, output, effects} <- FlowTarget.resolve_body(node, resolver, context, index),
         updated = %{resolver | body_result: output},
         {:ok, candidate} <- ValueResolver.resolve(node.definition.state.update, updated),
         {:ok, state} <- validate_state(node, candidate, :iterate_state_update, index + 1) do
      next = %{updated | iterate_state: state, iteration_index: index + 1}
      iterate(node, context, next, Enum.reverse(effects, reversed_effects))
    else
      {:error, error} ->
        {:error, CollectionSupport.position_error(error, node, %{iteration_index: index, state_revision: index})}
    end
  end

  defp complete?(node, resolver) do
    case ValueResolver.resolve(node.definition.completion, resolver) do
      {:ok, value} when is_boolean(value) ->
        {:ok, value}

      {:ok, value} ->
        {:error,
         Error.execution_error("invalid iterator completion condition operands", %{
           phase: :iterate_completion,
           node: node.name,
           iterations: resolver.iteration_index,
           reason: :invalid_boolean_operand,
           value: value,
           expression_path: [],
           retry: false
         })}

      {:error, error} ->
        {:error,
         CollectionSupport.position_error(error, node, %{
           phase: :iterate_completion,
           iterations: resolver.iteration_index
         })}
    end
  end

  defp validate_state(node, value, phase, revision) do
    details = %{node: node.name, phase: phase, state_revision: revision, retry: false}

    if is_map(value) and not is_struct(value) do
      validate_state_schema(node.definition.state.schema, value, details)
    else
      message =
        if phase == :iterate_state_initial,
          do: "iterator initial state must resolve to a plain map",
          else: "iterator state update must resolve to a plain map"

      state_error(message, value, details)
    end
  end

  defp state_error(message, value, details) do
    {:error, Error.execution_error(message, Map.merge(details, %{reason: :not_a_plain_map, value: value}))}
  end

  defp validate_state_schema(schema, value, details) do
    case ActionValidation.parse_preserving_shape(schema, value, details) do
      {:ok, validated} when is_map(validated) and not is_struct(validated) ->
        {:ok, validated}

      {:ok, validated} ->
        state_error("iterator state schema must return a plain map", validated, details)

      {:error, %Error.ValidationError{details: error_details} = reason} ->
        merged_details =
          error_details
          |> Map.merge(details)
          |> Map.put_new(:validation_message, Exception.message(reason))

        {:error, Error.validation_error("iterator state schema validation failed", merged_details)}
    end
  end

  defp exhausted(node, state, completed) do
    {:error,
     Error.execution_error("flow iterator exhausted maximum iterations", %{
       phase: :iterate_exhaustion,
       node: node.name,
       max_iterations: node.definition.max_iterations,
       completed_iterations: completed,
       state_revision: completed,
       state: state,
       retry: false
     })}
  end
end

defimpl Runic.Identity.Projectable, for: Jido.Exec.Node.Iterate do
  def identity_document(node),
    do: %{kind: :jido_flow_iterate, version: 1, id: inspect(node.id)}
end

defimpl Runic.Component, for: Jido.Exec.Node.Iterate do
  alias Jido.Exec.Node.Iterate
  alias Jido.Exec.Node.Lifecycle

  def connectable?(_node, _other), do: true

  def connect(%Iterate{} = node, parent, workflow), do: Lifecycle.connect(node, parent, workflow, :iterate)

  defdelegate source(node), to: Jido.Exec.Node.FlowTarget

  def hash(%Iterate{hash: hash}), do: hash
  def inputs(_node), do: [bindings: [type: :any, doc: "Iterate bindings"]]

  def outputs(_node) do
    [
      value: [type: :any, doc: "Iterate result"],
      effects: [type: :any, doc: "Ordered Iterate effects"],
      control: [type: :any, doc: "Iterate control result"]
    ]
  end
end
