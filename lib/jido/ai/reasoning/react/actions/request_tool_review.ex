defmodule Jido.AI.Reasoning.ReAct.Actions.RequestToolReview do
  alias Jido.Joi
  @moduledoc "Publishes one review request before the durable Flow wait."

  alias Jido.AI.Reasoning.ReAct.Guards
  alias Jido.AI.Thread.Projection

  use Jido.Action,
    id: "jido.ai/reasoning/react/actions/request-tool-review",
    vsn: 1,
    name: "jido_ai_react_request_tool_review",
    description: "Request approval for one tool call or group",
    schema: Joi.map(),
    output_schema: Joi.map()

  @window_ms 300_000

  @doc false
  @spec window_ms() :: pos_integer()
  def window_ms, do: @window_ms

  @impl Jido.Action
  def run(%{turn: turn}, context) do
    at = System.system_time(:millisecond)
    session = Jido.Session.decode!(turn.session)
    %{review_id: review_id} = identity = identity(turn)
    details = Map.take(identity, [:position, :tool_round, :tool_call_id])
    calls = selected_calls(turn)
    expires_at_ms = at + @window_ms

    data = %{
      review_id: review_id,
      session_id: session.id,
      thread_id: session.thread.id,
      request_id: turn.request_id,
      run_id: turn.run_id,
      timestamp_ms: at,
      expires_at_ms: expires_at_ms,
      options: [:approved, :denied],
      policy_reason: Map.get(turn.tool_selection, :reason) || "tool review required",
      tool_calls: calls
    }

    _result = dispatch_review_signal(context, Map.merge(data, details), Guards.output?(turn))

    next_session =
      Projection.observe(
        session,
        :ai_review,
        %{
          version: 1,
          status: :requested,
          review_id: review_id,
          expires_at_ms: expires_at_ms,
          options: [:approved, :denied],
          policy_reason: data.policy_reason,
          tool_calls: calls
        }
        |> Map.merge(details),
        identity,
        at
      )

    {:ok, %{turn: %{turn | review_id: review_id, session: Jido.Session.encode(next_session)}}}
  end

  @doc false
  @spec identity(map()) :: map()
  def identity(turn) do
    round = turn.tool_rounds + 1
    id = "review:#{turn.run_id}:#{round}"
    identity = %{review_id: id, request_id: turn.request_id, run_id: turn.run_id}

    case turn do
      %{tool_position: position} ->
        [call] = selected_calls(turn)

        Map.merge(identity, %{
          review_id: "#{id}:#{position}",
          tool_round: round,
          position: position,
          tool_call_id: call.id
        })

      _ ->
        identity
    end
  end

  defp selected_calls(%{tool_position: position} = turn), do: [Enum.fetch!(turn.model_outcome.tool_calls, position)]
  defp selected_calls(turn), do: turn.model_outcome.tool_calls

  defp dispatch_review_signal(context, data, guarded?) do
    {dispatch, data} =
      if guarded? do
        case Map.get(context, :jido_ai_review_dispatch) do
          nil -> {Map.get(context, :jido_ai_dispatch), Map.drop(data, [:tool_calls, :policy_reason, :tool_call_id])}
          reviewer -> {reviewer, data}
        end
      else
        {Map.get(context, :jido_ai_dispatch), data}
      end

    case dispatch do
      nil ->
        :ok

      dispatch ->
        with {:ok, signal} <-
               Jido.Agent.build_signal(context, "jido.ai.review.requested", data) do
          Jido.Signal.Dispatch.dispatch(signal, dispatch)
        end
    end
  end
end
