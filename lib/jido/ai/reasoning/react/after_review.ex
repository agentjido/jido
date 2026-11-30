defmodule Jido.AI.Reasoning.ReAct.AfterReview do
  alias Jido.AI.Reasoning.ReAct.Actions.{Advance, ExpandNext, FinishLoop, Resume}

  @moduledoc false

  use Jido.Flow,
    id: "jido.ai/reasoning/react/after-review",
    vsn: 1,
    name: "jido_ai_react_after_review",
    description: "Resume the fixed ReAct loop after an approved tool round",
    schema: Zoi.object(%{turn: Zoi.any(), routes: Zoi.map(unrecognized_keys: :preserve)}, unrecognized_keys: :preserve),
    output_schema: Zoi.map(unrecognized_keys: :preserve)

  flow do
    step "initialize",
      action: Resume,
      params: %{turn: input(:turn)}

    iterate "loop" do
      state(Zoi.map(unrecognized_keys: :preserve), initial: result("initialize"))
      action(Advance)
      params(%{state: state()})
      update(body_result())
      while(state(:done) == false)
      max_iterations(17)
    end

    invoke "continuation",
      decision: FinishLoop,
      expander: ExpandNext,
      params: %{state: result("loop", :state)}

    output result("continuation")
  end
end
