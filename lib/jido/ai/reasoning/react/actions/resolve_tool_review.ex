defmodule Jido.AI.Reasoning.ReAct.Actions.ResolveToolReview do
  alias Jido.Joi
  @moduledoc "Turns a durable wait result into an explicit graph decision."

  alias Jido.AI.{Budget, Reasoning.Result, Thread.Projection}
  alias Jido.AI.Reasoning.ReAct.Actions.RequestToolReview

  use Jido.Action,
    id: "jido.ai/reasoning/react/actions/resolve-tool-review",
    vsn: 1,
    name: "jido_ai_react_resolve_tool_review",
    description: "Resolve an approved, denied, or expired tool review",
    schema: Joi.map(),
    output_schema: Joi.map()

  @impl Jido.Action
  def run(%{turn: turn, decision: decision, routes: routes}, _context) do
    status = review_status(decision.selected)
    at = System.system_time(:millisecond)

    identity = review_identity(turn)

    session =
      Projection.observe(
        Jido.Session.decode!(turn.session),
        :ai_review,
        %{
          version: 1,
          status: status,
          selected: decision.selected,
          review_id: turn.review_id,
          decision: decision_payload(decision)
        }
        |> Map.merge(Map.take(identity, [:position, :tool_round, :tool_call_id])),
        identity,
        at
      )

    turn = %{turn | review_id: nil, session: Jido.Session.encode(session)}

    case status do
      :approved ->
        continue(turn, routes)

      :denied when is_map_key(turn, :tool_position) and turn.tool_selection.on_denial == :continue ->
        continue(Map.put(turn, :review_denied_at_ms, at), routes)

      :denied ->
        {:ok, complete(turn, :review, "tool use was denied")}

      :expired ->
        {:ok, complete(turn, :review, "tool review expired")}
    end
  end

  defp review_identity(%{tool_position: _} = turn), do: RequestToolReview.identity(turn)

  defp review_identity(turn),
    do: %{review_id: turn.review_id, request_id: turn.request_id, run_id: turn.run_id}

  defp continue(turn, routes) do
    case Budget.resources(turn) do
      :ok ->
        {:ok, %{kind: :tools, input: %{turn: turn, routes: routes}, target: Map.fetch!(routes, :tools)}}

      {:error, _budget, reason} ->
        {:ok, complete(turn, :limits, reason)}
    end
  end

  defp review_status("approved"), do: :approved
  defp review_status("denied"), do: :denied
  defp review_status("expired"), do: :expired

  defp decision_payload(%{value: value}) when is_map(value) do
    Map.take(value, [:review_id, :request_id, :run_id, :actor_id, :reason])
  end

  defp decision_payload(_decision), do: %{}

  defp complete(turn, code, reason) do
    %{
      kind: :complete,
      output: %{
        turn: turn,
        result: Result.blocked(code, reason)
      }
    }
  end
end
