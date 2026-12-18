defmodule Jido.AI.Reasoning.ReAct.Actions.Advance do
  alias Jido.AI.Reasoning.ReAct
  alias Jido.AI.Reasoning.ReAct.Actions.AdvanceLoop
  alias Jido.Joi

  @moduledoc "Runs one transition of the fixed ReAct loop."

  use Jido.Action,
    id: "jido.ai/reasoning/react/actions/advance",
    vsn: 1,
    name: "jido_ai_react_advance",
    description: "Advance the fixed ReAct loop by one model transition",
    schema: Joi.object(%{state: Joi.map()}),
    output_schema: Joi.map()

  @impl Jido.Action
  def run(%{state: state}, context) do
    routes = %{model: ReAct.AfterReview, review: ReAct.ToolReview, tools: ReAct.AfterReview}
    AdvanceLoop.run(%{state: state, routes: routes}, context)
  end
end
