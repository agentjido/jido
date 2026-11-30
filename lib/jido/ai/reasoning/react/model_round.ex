defmodule Jido.AI.Reasoning.ReAct.ModelRound do
  @moduledoc "Projects context and runs one guarded provider attempt."

  alias Jido.AI.Reasoning.Actions.{
    CallModel,
    GuardOutput,
    ProjectConversation,
    RecordModelAttempt
  }

  alias Jido.AI.Reasoning.ReAct.Actions.{DecideNext, DetectToolCycle, ExpandNext}

  use Jido.Flow,
    id: "jido.ai/reasoning/react/model-round",
    vsn: 1,
    name: "jido_ai_react_model_round",
    schema: Zoi.object(%{turn: Zoi.any(), routes: Zoi.map(unrecognized_keys: :preserve)}, unrecognized_keys: :preserve),
    output_schema: Zoi.map(unrecognized_keys: :preserve)

  flow do
    step "project",
      action: ProjectConversation,
      params: %{turn: input(:turn)}

    step "model",
      action: CallModel,
      params: %{
        turn: result("project", :turn),
        context: result("project", :context)
      }

    step "output_guard",
      action: GuardOutput,
      params: %{
        turn: result("model", :turn),
        outcome: result("model", :outcome)
      }

    step "record_attempt",
      action: RecordModelAttempt,
      params: %{
        turn: result("model", :turn),
        outcome: result("model", :outcome),
        context: result("model", :context),
        output_allowed: result("output_guard", :allowed),
        output_reason: result("output_guard", :reason)
      }

    step "detect_cycle",
      action: DetectToolCycle,
      params: %{turn: result("record_attempt", :turn)}

    invoke "next",
      decision: DecideNext,
      expander: ExpandNext,
      params: %{turn: result("detect_cycle", :turn), routes: input(:routes)}

    output result("next")
  end
end
