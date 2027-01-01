defmodule Jido.AI.Reasoning.ChainOfDraft do
  alias Jido.Joi
  @moduledoc "A compact, graph-first Chain of Draft reasoning recipe."

  alias Jido.AI.Reasoning.Actions.{DecideInput, ExpandDecision, FinalizeTurn, GuardInput, StartRequest}

  @default_instructions """
  Think step by step, but keep each draft step to at most five words.
  Return concise intermediate drafts and one final answer.
  """

  use Jido.Flow,
    id: "jido.ai/reasoning/chain-of-draft",
    vsn: 1,
    name: "jido_ai_reasoning_chain_of_draft",
    description: "A concise draft chain and final answer graph",
    schema: Jido.AI.Reasoning.recipe_schema(@default_instructions, %{max_tokens: 256, temperature: 0.0}),
    output_schema: Joi.object(%{state: Joi.map(), response: Joi.map()})

  @doc "Returns the default Chain of Draft instructions."
  @spec default_instructions() :: String.t()
  def default_instructions, do: @default_instructions

  flow do
    step "start_request",
      action: StartRequest,
      params: %{
        flow: %{id: "jido.ai/reasoning/chain-of-draft", vsn: 1},
        input: input(:input),
        instructions: input(:instructions),
        model: input(:model),
        fallback_models: [],
        options: input(:options),
        prompt_cache: input(:prompt_cache),
        output_schema: %{
          "type" => "object",
          "properties" => %{
            "drafts" => %{
              "type" => "array",
              "minItems" => 1,
              "items" => %{"type" => "string", "minLength" => 1}
            },
            "answer" => %{"type" => "string", "minLength" => 1}
          },
          "required" => ["drafts", "answer"],
          "additionalProperties" => false
        },
        context_window: input(:context),
        max_model_calls: 1,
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
        target: value(Jido.AI.Reasoning.ChainOfDraft.ModelRound)
      }

    step "finalize", action: FinalizeTurn, params: %{outcome: result("reason")}
    output result("finalize")
  end
end
