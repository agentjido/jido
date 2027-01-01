defmodule Jido.AI.Reasoning.ReAct.Actions.RecordToolResults do
  alias Jido.Joi
  @moduledoc "Appends ordered tool results to the Session."

  alias Jido.AI.{Thread.Projection, ToolResult}
  alias Jido.Telemetry.AI, as: Telemetry

  use Jido.Action,
    id: "jido.ai/reasoning/react/actions/record-tool-results",
    vsn: 1,
    name: "jido_ai_react_record_tool_results",
    description: "Record tool results and continue the Agent graph",
    schema: Joi.map(),
    output_schema: Joi.map()

  @impl Jido.Action
  def run(%{turn: turn, results: results}, context) do
    session_result =
      Enum.reduce_while(
        results,
        {:ok, Jido.Session.decode!(turn.session), []},
        fn
          # Preserve completed calls. The next budget check terminates this request.
          %{outcome: %{status: :ok, value: %{budget_exhausted: true}}}, acc ->
            {:halt, acc}

          %{outcome: %{status: :ok, value: %{guard_failure: stage}}}, _acc ->
            {:halt, {:error, {:tool_guard_failed, stage}}}

          %{outcome: %{status: :error, error: %{details: %{reason: :jido_tool_result_store, storage_reason: reason}}}},
          _acc ->
            {:halt, {:error, {:jido_tool_result_store, reason}}}

          result, {:ok, session, attempts} ->
            execution = execution(result)
            normalized = normalized_result(execution, turn.max_tool_output_bytes)
            refs = refs(turn, result.id)
            attempt = tool_attempt(turn, result, execution, normalized)
            session = Projection.observe(session, :ai_tool_attempt, attempt, refs, execution.completed_at_ms)

            message = %{
              role: :tool,
              content: normalized.content_parts || "",
              name: result.name,
              tool_call_id: result.id,
              output: normalized.model_content,
              metadata: message_metadata(normalized)
            }

            case Projection.append(session, message, refs, execution.completed_at_ms) do
              {:ok, next} -> {:cont, {:ok, next, attempts ++ [attempt]}}
              error -> {:halt, error}
            end
        end
      )

    with {:ok, session, attempts} <- session_result do
      correlation = %{
        agent_id: context[:agent_id],
        turn_id: context[:turn_id] || turn.request_id,
        request_id: turn.request_id,
        run_id: turn.run_id,
        session_id: session.id,
        thread_id: session.thread.id
      }

      Enum.each(attempts, &Telemetry.record_tool_result(correlation, &1))
      errors = Enum.count(attempts, &(&1.status == :error))

      next_turn = %{
        turn
        | session: Jido.Session.encode(session),
          model_attempt: 0,
          tool_call_count: turn.tool_call_count + length(attempts),
          tool_error_count: turn.tool_error_count + errors,
          tool_attempts: turn.tool_attempts ++ attempts
      }

      {:ok, %{turn: advance(next_turn)}}
    end
  end

  @doc false
  @spec more_calls?(map()) :: boolean()
  def more_calls?(%{tool_position: position} = turn), do: position + 1 < length(turn.model_outcome.tool_calls)
  def more_calls?(_turn), do: false

  defp advance(turn) do
    turn = Map.delete(turn, :review_denied_at_ms)

    if more_calls?(turn) do
      %{turn | tool_position: turn.tool_position + 1}
    else
      Map.delete(%{turn | model_outcome: nil, tool_rounds: turn.tool_rounds + 1}, :tool_position)
    end
  end

  defp execution(%{outcome: %{status: :ok, value: %{outcome: outcome} = execution}})
       when is_map(outcome),
       do: execution

  defp execution(%{outcome: %{status: :ok, value: %{normalized: normalized} = execution}})
       when is_map(normalized),
       do: execution

  defp execution(result) do
    now = System.system_time(:millisecond)

    %{
      version: 1,
      call: %{id: result.id, name: result.name, arguments: %{}},
      tool: %{kind: :unknown, name: result.name},
      outcome: outer_outcome(result.outcome),
      started_at_ms: now,
      completed_at_ms: now,
      duration_ms: 0,
      effects_count: 0
    }
  end

  defp outer_outcome(%{status: :error, error: error}), do: %{status: :error, error: error}
  defp outer_outcome(_outcome), do: %{status: :error, error: :invalid_tool_execution}

  defp normalized_result(%{normalized: normalized}, _max_bytes), do: normalized
  defp normalized_result(%{outcome: outcome}, max_bytes), do: ToolResult.normalize(outcome, max_bytes)

  defp tool_attempt(turn, result, execution, normalized) do
    attempt = %{
      version: 1,
      tool_call_id: result.id,
      tool_name: result.name,
      tool: execution.tool,
      status: normalized.status,
      input: execution.call.arguments,
      output: normalized.model_content,
      content: normalized.content_parts,
      error: normalized.error,
      metadata: normalized.metadata,
      result_metadata: normalized.result_metadata,
      started_at_ms: execution.started_at_ms,
      completed_at_ms: execution.completed_at_ms,
      duration_ms: execution.duration_ms,
      effects_count: execution.effects_count,
      tool_round: turn.tool_rounds + 1,
      review: review(turn, result.name)
    }

    case execution do
      %{rejection_stage: stage, execution_status: status} ->
        Map.merge(attempt, %{rejection_stage: stage, execution_status: status})

      _ ->
        attempt
    end
  end

  defp review(%{review_denied_at_ms: _}, _name), do: %{required: true, status: :denied}

  defp review(turn, name) do
    required = name in Map.get(turn, :review_tools, [])
    %{required: required, status: if(required, do: :approved, else: :not_required)}
  end

  defp message_metadata(normalized) do
    normalized.metadata
    |> Map.put(:status, normalized.status)
    |> maybe_put(:tool_result_metadata, normalized.result_metadata)
  end

  defp refs(turn, tool_call_id) do
    %{request_id: turn.request_id, run_id: turn.run_id, tool_call_id: tool_call_id}
  end

  defp maybe_put(map, _key, value) when value == %{}, do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
