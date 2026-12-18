defmodule Jido.AI.Reasoning.ReAct.AfterReview do
  alias Jido.AI.Reasoning.ReAct
  alias Jido.AI.Reasoning.ReAct.Actions.{AdvanceLoop, ExpandNext, FinishLoop, Resume}
  alias Jido.Joi

  @moduledoc false

  use Jido.Flow,
    id: "jido.ai/reasoning/react/after-review",
    vsn: 1,
    name: "jido_ai_react_after_review",
    description: "Resume the fixed ReAct loop after an approved tool round",
    schema: Joi.object(%{turn: Joi.any(), routes: Joi.map()}),
    output_schema: Joi.map()

  flow do
    step "initialize",
      action: Resume,
      params: %{turn: input(:turn)}

    iterate "loop" do
      state(Joi.map(), initial: result("initialize"))
      action(AdvanceLoop)

      params(%{
        state: state(),
        routes: value(%{model: ReAct.AfterReview, review: ReAct.ToolReview, tools: ReAct.AfterReview})
      })

      update(body_result())
      while(state(:done) == false)
      # The resumed loop can use the remaining model calls before the final stop.
      max_iterations(65)
    end

    invoke "continuation",
      decision: FinishLoop,
      expander: ExpandNext,
      params: %{state: result("loop", :state)}

    output result("continuation")
  end
end
