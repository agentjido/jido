defmodule Jido.AI.Reasoning.ReAct.Actions.ExpandNext do
  alias Jido.Joi
  @moduledoc "Expands each trusted AI routing decision into its next executable."

  alias Jido.AI.Reasoning.Actions.FinalizeTurn
  alias Jido.AI.Budget
  alias Jido.AI.Reasoning.ReAct.{ToolReview, ToolRound}
  alias Jido.AI.Reasoning.Result

  use Jido.Action,
    id: "jido.ai/reasoning/react/actions/expand-next",
    vsn: 1,
    name: "jido_ai_react_expand_next",
    description: "Expand a trusted AI graph routing decision",
    schema: Joi.map(),
    output_schema: Joi.map()

  @impl Jido.Action
  def run(%{kind: :complete, output: output}, _context),
    do: {:continue, %{outcome: output}, FinalizeTurn}

  def run(%{kind: :model, input: input, target: target}, context),
    do: continue_or_handoff(input, target, context)

  def run(%{kind: :review, input: %{turn: %{tool_position: position} = turn, routes: routes} = input}, context) do
    # A completed call can exhaust the deadline before the next wait or operation.
    case Budget.resources(turn) do
      :ok ->
        call = Enum.fetch!(turn.model_outcome.tool_calls, position)

        if call.name in turn.review_tools do
          continue_or_handoff(input, ToolReview.for_call(turn), context)
        else
          run(%{kind: :tools, input: input, target: routes.tools}, context)
        end

      {:error, _budget, reason} ->
        outcome = %{turn: turn, result: Result.blocked(:limits, reason)}
        continue_or_handoff(%{outcome: outcome}, FinalizeTurn, context)
    end
  end

  def run(%{kind: :review, input: input, target: target}, context),
    do: continue_or_handoff(input, target, context)

  def run(%{kind: :tools, input: %{turn: turn} = input, target: target}, context) do
    handoff? = Jido.Exec.supports?(context, :waits)

    with {:ok, flow} <-
           ToolRound.build(turn, context,
             continuation: target,
             handoff_continuation: handoff?
           ) do
      continue_or_handoff(input, flow, context)
    end
  end

  def run(%{kind: :tools}, _context), do: {:error, :invalid_tool_calls}

  defp continue_or_handoff(input, target, context) do
    if Jido.Exec.supports?(context, :waits),
      do: {:handoff, input, target},
      else: {:continue, input, target}
  end
end
