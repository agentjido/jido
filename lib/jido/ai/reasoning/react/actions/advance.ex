defmodule Jido.AI.Reasoning.ReAct.Actions.Advance do
  alias Jido.AI.Reasoning.Actions.{
    CallModel,
    GuardOutput,
    ProjectConversation,
    RecordModelAttempt
  }

  alias Jido.AI.Reasoning.ReAct
  alias Jido.AI.Reasoning.ReAct.Actions.{DecideNext, DetectToolCycle}
  alias Jido.AI.Reasoning.ReAct.ToolRound

  @moduledoc "Runs one transition of the fixed ReAct loop."

  @routes %{
    model: ReAct.AfterReview,
    review: ReAct.ToolReview,
    tools: ReAct.AfterReview
  }

  use Jido.Action,
    id: "jido.ai/reasoning/react/actions/advance",
    vsn: 1,
    name: "jido_ai_react_advance",
    description: "Advance the fixed ReAct loop by one model transition",
    schema: Zoi.object(%{state: Zoi.map(unrecognized_keys: :preserve)}, unrecognized_keys: :preserve),
    output_schema: Zoi.map(unrecognized_keys: :preserve)

  @impl Jido.Action
  def run(%{state: %{done: false, turn: turn}}, context) do
    with {:ok, %{turn: projected_turn, context: model_context}, first} <-
           call(ProjectConversation, %{turn: turn}, context),
         {:ok, %{turn: called_turn, context: completed_context, outcome: outcome}, second} <-
           call(CallModel, %{turn: projected_turn, context: model_context}, context),
         {:ok, guard, third} <-
           call(GuardOutput, %{turn: called_turn, outcome: outcome}, context),
         {:ok, %{turn: recorded_turn}, fourth} <-
           call(
             RecordModelAttempt,
             %{
               turn: called_turn,
               outcome: outcome,
               context: completed_context,
               output_allowed: guard.allowed,
               output_reason: guard.reason
             },
             context
           ),
         {:ok, %{turn: checked_turn}, fifth} <-
           call(DetectToolCycle, %{turn: recorded_turn}, context),
         {:ok, decision, sixth} <-
           call(DecideNext, %{turn: checked_turn, routes: @routes}, context) do
      effects = first ++ second ++ third ++ fourth ++ fifth ++ sixth
      transition(decision, context, effects)
    end
  end

  def run(%{state: %{done: true} = state}, _context), do: {:ok, state}

  defp transition(%{kind: kind} = decision, _context, effects) when kind in [:complete, :review] do
    result(%{decision: decision, done: true}, effects)
  end

  defp transition(%{kind: :model, input: %{turn: turn}}, _context, effects) do
    result(%{decision: nil, done: false, turn: turn}, effects)
  end

  defp transition(%{kind: :tools, input: %{turn: turn}}, context, effects) do
    with {:ok, next_turn, tool_effects} <- ToolRound.run(turn, context) do
      result(%{decision: nil, done: false, turn: next_turn}, effects ++ tool_effects)
    end
  end

  defp call(action, params, context) do
    case Jido.Exec.run(action, params, context) do
      {:ok, output} -> {:ok, output, []}
      {:ok, output, effects} -> {:ok, output, effects}
      {:error, _error} = error -> error
    end
  end

  defp result(state, []), do: {:ok, state}
  defp result(state, effects), do: {:ok, state, effects}
end
