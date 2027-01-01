defmodule Jido.AI.Reasoning.TreeOfThoughts do
  alias Jido.Joi
  @moduledoc "Generates, evaluates, selects, and synthesizes a small thought tree."

  alias Jido.AI.Reasoning.Actions.{DecideInput, ExpandDecision, FinalizeTurn, GuardInput, StartRequest}

  @default_instructions """
  Explore several different candidate paths. Evaluate weak and strong paths,
  select the useful candidates, and synthesize one final answer.
  """

  use Jido.Flow,
    id: "jido.ai/reasoning/tree-of-thoughts",
    vsn: 1,
    name: "jido_ai_reasoning_tree_of_thoughts",
    description: "Generate, evaluate, select, and synthesize candidate thoughts",
    schema: Jido.AI.Reasoning.recipe_schema(@default_instructions, %{max_tokens: 1536, temperature: 0.4}),
    output_schema: Joi.object(%{state: Joi.map(), response: Joi.map()})

  @doc "Returns the default Tree of Thoughts instructions."
  @spec default_instructions() :: String.t()
  def default_instructions, do: @default_instructions

  flow do
    step "start_request",
      action: StartRequest,
      params: %{
        flow: %{id: "jido.ai/reasoning/tree-of-thoughts", vsn: 1},
        input: input(:input),
        instructions: input(:instructions),
        model: input(:model),
        fallback_models: [],
        options: input(:options),
        prompt_cache: input(:prompt_cache),
        context_window: input(:context),
        max_model_calls: 3,
        max_retries: 0,
        max_elapsed_ms: input([:limits, :elapsed_ms]),
        max_input_chars: input([:limits, :input_chars]),
        max_input_bytes: input([:limits, :input_bytes]),
        max_input_tokens: input([:limits, :input_tokens]),
        max_output_tokens: input([:limits, :output_tokens]),
        max_total_tokens: input([:limits, :total_tokens]),
        max_total_cost: input([:limits, :total_cost]),
        max_output_chars: input([:limits, :output_chars])
      }

    step "input_guard", action: GuardInput, params: %{turn: result("start_request")}

    invoke "reason",
      decision: DecideInput,
      expander: ExpandDecision,
      params: %{
        turn: result("start_request"),
        guard: result("input_guard"),
        target: value(Jido.AI.Reasoning.TreeOfThoughts.ModelRound)
      }

    step "finalize", action: FinalizeTurn, params: %{outcome: result("reason")}
    output result("finalize")
  end
end
