defmodule Jido.AI.Reasoning.ReAct.Actions.ExecuteTool do
  alias Jido.Joi
  @moduledoc "Executes one resolved tool and returns a timed observation envelope."

  alias Jido.AI.Reasoning.ReAct.Guards
  alias Jido.AI.{Budget, ToolResult, ToolSource}

  use Jido.Action,
    id: "jido.ai/reasoning/react/actions/execute-tool",
    vsn: 1,
    name: "jido_ai_react_execute_tool",
    description: "Execute one static or dynamic tool through the Agent graph",
    schema: Joi.object(%{call: Joi.map()}),
    output_schema: Joi.map()

  @impl Jido.Action
  def run(%{sequential_budget: budget} = params, context) do
    # A preceding call can consume the rest of the round's time.
    case Budget.resources(budget) do
      :ok -> run_call(params, context)
      {:error, :elapsed_ms, _} -> {:ok, %{budget_exhausted: true}}
    end
  end

  def run(params, context), do: run_call(params, context)

  defp run_call(%{call: call} = params, context) do
    recorder = Jido.Exec.Runtime.tool_recorder()
    execute = fn -> observe(call, Map.put(context, :jido_tool_call_id, call.id)) end

    result =
      case params do
        %{slot: slot, max_output_bytes: max_bytes} when is_function(recorder, 3) ->
          identity = Map.take(call, [:name, :arguments, :params, :executor, :tool, :tool_guards])
          recorder.(slot, {identity, max_bytes}, fn -> normalize_observation(execute.(), max_bytes) end)

        _ ->
          {:ok, execute.()}
      end

    case result do
      {:ok, {%{guard_failure: stage}, _}} when is_map_key(params, :sequential_budget) ->
        {:error, {:tool_guard_failed, stage}}

      {:ok, {observation, effects}} ->
        # A replay can receive a new provider ID for the same validated call.
        observation = put_in(observation.call.id, call.id)
        if effects == [], do: {:ok, observation}, else: {:ok, observation, effects}

      {:error, reason} ->
        {:error,
         Jido.Error.execution_error("Could not confirm the tool result", %{
           reason: :jido_tool_result_store,
           storage_reason: reason
         })}
    end
  end

  defp normalize_observation({observation, effects}, max_bytes) do
    {outcome, observation} = Map.pop!(observation, :outcome)
    normalized = outcome |> ToolResult.normalize(max_bytes) |> Map.delete(:value)
    {Map.put(observation, :normalized, normalized), effects}
  end

  defp observe(call, context) do
    started_at_ms = System.system_time(:millisecond)
    started_at = System.monotonic_time(:millisecond)

    {outcome, effects, fields} = guarded_execution(call, context)
    outcome = ToolResult.portable_outcome(outcome)
    completed_at_ms = System.system_time(:millisecond)

    observation = %{
      version: 1,
      call: Map.take(call, [:id, :name, :arguments]),
      tool: call.tool,
      outcome: outcome,
      started_at_ms: started_at_ms,
      completed_at_ms: completed_at_ms,
      duration_ms: max(System.monotonic_time(:millisecond) - started_at, 0),
      effects_count: length(effects)
    }

    {Map.merge(observation, fields), effects}
  end

  # Both decisions belong inside the receipt. A confirmed replay must not
  # rerun a guard, and a withheld value must never reach the receipt encoder.
  defp guarded_execution(%{tool_guards: guards} = call, context) do
    params = %{call: Map.take(call, [:id, :name, :arguments, :params]), tool: call.tool}

    case Guards.check_tool(guards[:tool_call], params, context) do
      :ok ->
        {outcome, effects} = execute(call, context)
        check_result(guards[:tool_result], params, context, outcome, effects)

      decision ->
        rejected(decision, :tool_call, :skipped, [])
    end
  end

  defp guarded_execution(call, context) do
    {outcome, effects} = execute(call, context)
    {outcome, effects, %{}}
  end

  defp check_result(nil, _params, _context, outcome, effects), do: {outcome, effects, %{}}

  defp check_result(guard, params, context, outcome, effects) do
    case Guards.check_tool(guard, Map.put(params, :outcome, outcome), context) do
      :ok -> {outcome, effects, %{}}
      decision -> rejected(decision, :tool_result, outcome.status, effects)
    end
  end

  defp rejected({:reject, reason, retryable?}, stage, status, effects) do
    type = if stage == :tool_call, do: :tool_call_rejected, else: :tool_result_withheld
    error = %{type: type, message: reason, retryable?: retryable?}
    fields = %{rejection_stage: stage, execution_status: status}
    {%{status: :error, error: error}, effects, fields}
  end

  defp rejected(:error, stage, _status, _effects) do
    # Persist only a safe failure marker. The join stops the Turn even
    # though the parallel node collects ordinary tool errors.
    error = %{type: :tool_guard_failed, message: "Tool guard failed"}
    {%{status: :error, error: error}, [], %{guard_failure: stage}}
  end

  defp execute(%{executor: %{kind: :action, target: action}, params: params}, context) do
    action
    |> Jido.Exec.run(params, context)
    |> normalize_result()
  end

  defp execute(%{executor: %{kind: :flow, target: flow}, params: params}, context) do
    flow
    |> Jido.Exec.run(params, context)
    |> normalize_result()
  end

  defp execute(%{executor: %{kind: :source} = source, id: id, name: name, params: params}, context) do
    source
    |> ToolSource.run(%{id: id, name: name, arguments: params}, context)
    |> normalize_result()
  end

  defp normalize_result({:ok, %Jido.Action.Output{kind: :preserve, value: value}}),
    do: normalize_result({:ok, value})

  defp normalize_result({:ok, %Jido.Action.Output{kind: :preserve, value: value}, effects}),
    do: normalize_result({:ok, value, effects})

  defp normalize_result({:ok, value}), do: {%{status: :ok, value: value}, []}

  defp normalize_result({:ok, value, effects}) when is_list(effects) do
    if List.improper?(effects),
      do: {%{status: :error, error: portable_error(:invalid_tool_effects)}, []},
      else: {%{status: :ok, value: value}, effects}
  end

  defp normalize_result({:error, %ReqLLM.ToolResult{} = error}),
    do: {%{status: :error, error: error}, []}

  defp normalize_result({:error, error}),
    do: {%{status: :error, error: portable_error(error)}, []}

  defp portable_error(error) do
    error
    |> Jido.Error.to_map()
    |> Map.take([:type, :message, :retryable?])
  end
end
