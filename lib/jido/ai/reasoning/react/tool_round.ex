defmodule Jido.AI.Reasoning.ReAct.ToolRound do
  @moduledoc false

  alias Jido.AI.Reasoning.ReAct.Actions.{ExecuteTool, ExpandNext, RecordToolResults}
  alias Jido.AI.Toolset
  alias Jido.Flow.Ref
  alias Jido.Joi
  alias Jido.Telemetry.AI, as: Telemetry

  @doc false
  @spec run(map(), map()) :: {:ok, map(), [term()]} | {:error, term()}
  def run(turn, context) when is_map(turn) and is_map(context) do
    with {:ok, flow} <- build(turn, context) do
      max_concurrency = Jido.Exec.Runtime.max_concurrency()

      case Jido.Exec.run(flow, %{turn: turn}, context, max_concurrency: max_concurrency) do
        {:ok, %{turn: next_turn}} -> {:ok, next_turn, []}
        {:ok, %{turn: next_turn}, effects} -> {:ok, next_turn, effects}
        {:error, _error} = error -> error
      end
    end
  end

  @doc false
  @spec build(map(), map(), keyword()) :: {:ok, Jido.Flow.t()} | {:error, term()}
  def build(turn, context, opts \\ [])
      when is_map(turn) and is_map(context) and is_list(opts) do
    with {:ok, batch} <- resolve_calls(turn.tools, turn.model_outcome.tool_calls),
         calls = selected_calls(batch, turn),
         :ok <- Telemetry.record_tool_calls(context, tool_call_index(batch)) do
      build_flow(
        calls,
        turn,
        Keyword.get(opts, :continuation),
        Keyword.get(opts, :handoff_continuation, false)
      )
    end
  end

  defp selected_calls(batch, %{tool_position: position}), do: [Enum.fetch!(batch, position)]
  defp selected_calls(batch, _turn), do: batch

  defp resolve_calls(tools, calls) when is_list(calls) and calls != [] do
    calls
    |> Enum.reduce_while({:ok, []}, fn call, {:ok, resolved} ->
      case Toolset.resolve_call(tools, call) do
        {:ok, value} -> {:cont, {:ok, [value | resolved]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, resolved} -> {:ok, Enum.reverse(resolved)}
      error -> error
    end
  end

  defp resolve_calls(_tools, calls), do: {:error, {:invalid_tool_calls, calls}}

  defp build_flow(calls, turn, continuation, handoff_continuation?) do
    {steps, results} = execution(calls, turn)
    components = steps ++ [record(results)]

    {schema, components, output} =
      if continuation do
        {
          Joi.object(%{turn: Joi.any(), routes: Joi.map()}),
          components ++ [continuation(continuation, handoff_continuation?, turn)],
          Ref.result("model")
        }
      else
        {Joi.object(%{turn: Joi.any()}), components, Ref.result("record")}
      end

    Jido.Flow.new(%{
      name: "jido_ai_tool_round",
      description: "Execute one validated ReAct tool round",
      schema: schema,
      output_schema: Joi.map(),
      components: components,
      output: output
    })
  end

  # A human refusal is an observation, never an invocation or an execution receipt.
  defp execution([call], %{review_denied_at_ms: now}) do
    error = %{type: :tool_review_denied, message: "Tool use was denied", retryable?: false}

    skipped = %{
      version: 1,
      call: Map.take(call, [:id, :name, :arguments]),
      tool: call.tool,
      outcome: %{status: :error, error: error},
      execution_status: :skipped,
      rejection_stage: :review,
      started_at_ms: now,
      completed_at_ms: now,
      duration_ms: 0,
      effects_count: 0
    }

    {[], [result(call, %{status: :ok, value: skipped})]}
  end

  defp execution(calls, turn) do
    guards = Map.take(Map.get(turn, :react_guards, %{}), [:tool_call, :tool_result])

    actions =
      Enum.with_index(calls, fn call, index ->
        %{
          name: action_name(Map.get(turn, :tool_position, index)),
          action: ExecuteTool,
          params:
            Map.put(receipt_params(turn, Map.get(turn, :tool_position, index)), :call, execution_call(call, guards))
        }
      end)

    schedule(actions, calls, turn)
  end

  defp schedule(actions, calls, %{tool_selection: %{execution: :sequential}} = turn) do
    budget = Map.take(turn, [:started_at_ms, :max_elapsed_ms])
    # Explicit edges preserve order at any host concurrency, including on a resumed graph.
    steps =
      Enum.with_index(actions, fn action, index ->
        needs = if index == 0, do: [], else: [action_name(index - 1)]

        action
        |> Map.merge(%{kind: :step, needs: needs})
        |> put_in([:params, :sequential_budget], budget)
      end)

    results =
      Enum.zip_with(calls, actions, fn call, action ->
        result(call, %{status: :ok, value: Ref.result(action.name)})
      end)

    {steps, results}
  end

  defp schedule(actions, calls, _turn) do
    group = %{kind: :parallel, name: "tools", on_error: :collect_errors, actions: actions}
    results = Enum.with_index(calls, fn call, index -> result(call, Ref.result("tools", [index])) end)
    {[group], results}
  end

  defp execution_call(call, guards) do
    call = Map.take(call, [:id, :name, :arguments, :params, :executor, :tool])
    if map_size(guards) == 0, do: call, else: Map.put(call, :tool_guards, guards)
  end

  defp receipt_params(%{run_id: run_id, tool_rounds: round, max_tool_output_bytes: limit}, index),
    do: %{slot: "#{run_id}/#{round}:#{index}", max_output_bytes: limit}

  defp receipt_params(_turn, _index), do: %{}

  defp record(results) do
    %{
      kind: :step,
      name: "record",
      action: RecordToolResults,
      params: %{
        turn: Ref.input(:turn),
        results: results
      }
    }
  end

  defp continuation(target, false, _turn) do
    %{
      kind: :subflow,
      name: "model",
      flow: target,
      params: %{turn: Ref.result("record", :turn), routes: Ref.input(:routes)}
    }
  end

  defp continuation(target, true, turn) do
    kind = if RecordToolResults.more_calls?(turn), do: :review, else: :model

    %{
      kind: :handoff,
      name: "model",
      selector: ExpandNext,
      params: %{
        kind: kind,
        input: %{turn: Ref.result("record", :turn), routes: Ref.input(:routes)},
        target: target
      }
    }
  end

  defp result(call, outcome), do: %{id: call.id, name: call.name, outcome: outcome}

  defp tool_call_index(calls) do
    calls
    |> Enum.with_index()
    |> Map.new(fn {call, index} ->
      telemetry =
        call
        |> Map.take([:id, :name, :description])
        |> Map.put(:action, tool_action(call.executor))

      {action_name(index), telemetry}
    end)
  end

  defp tool_action(%{kind: :action, target: action}), do: action
  defp tool_action(%{kind: :flow, target: flow}), do: flow
  defp tool_action(%{kind: :source, module: module}), do: module

  defp action_name(index), do: "tool_#{index}"
end
