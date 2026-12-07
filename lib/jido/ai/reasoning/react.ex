defmodule Jido.AI.Reasoning.ReAct do
  alias Jido.Joi

  @moduledoc """
  The canonical graph-first ReAct reasoning recipe.

  The root Flow starts the request, applies the default input guard, runs one
  fixed Iterate graph, and finalizes the terminal outcome. Model rounds, tool
  review, and all recipe Actions are public modules under this namespace.
  See `Jido.AI.Reasoning.ReAct.Guards` to add Agent guard Actions.
  """

  alias Jido.AI.Reasoning.Actions.{GuardInput, StartRequest}
  alias Jido.AI.Reasoning.ReAct.Actions.{Advance, ExpandNext, FinishLoop, Initialize}

  @default_instructions "Answer concisely. Use the available tools when they help. You can request multiple tools in one response."

  use Jido.Flow,
    id: "jido.ai/reasoning/react",
    vsn: 1,
    name: "jido_ai_reasoning_react",
    description: "A persisted conversation, model, and parallel tool graph",
    schema:
      Joi.object(
        %{
          input: Joi.union([Joi.string(), Joi.list(Joi.map())]),
          instructions: Joi.string() |> Joi.default(@default_instructions),
          model: Joi.string() |> Joi.default("openai:gpt-4o-mini"),
          fallback_models: Joi.list(Joi.string()) |> Joi.default([]),
          options:
            Jido.AI.ModelOptions.schema()
            |> Joi.default(%{}),
          prompt_cache: Jido.AI.Reasoning.prompt_cache_schema(),
          stream: Joi.boolean() |> Joi.default(false),
          output_schema: Joi.map() |> Joi.nullable() |> Joi.default(nil),
          review_tools: Joi.boolean() |> Joi.default(false),
          tool_policy:
            Joi.object(
              %{
                visible: Joi.list(Joi.string()) |> Joi.default([]),
                hidden: Joi.list(Joi.string()) |> Joi.default([]),
                review: Joi.list(Joi.string()) |> Joi.default([]),
                requirement:
                  Joi.enum([:optional, :required, :disabled])
                  |> Joi.default(:optional),
                reason: Joi.string() |> Joi.nullable() |> Joi.default(nil)
              },
              unrecognized_keys: :error
            )
            |> Joi.default(%{
              visible: [],
              hidden: [],
              review: [],
              requirement: :optional,
              reason: nil
            }),
          context: Jido.AI.Reasoning.context_schema(),
          limits:
            Jido.AI.Reasoning.limits_schema(
              %{
                model_calls: Joi.integer(gte: 1, lte: 64) |> Joi.default(8),
                tool_rounds: Joi.integer(gte: 0, lte: 32) |> Joi.default(4),
                tool_calls: Joi.integer(gte: 1, lte: 64) |> Joi.default(8),
                retries: Joi.integer(gte: 0, lte: 4) |> Joi.default(1),
                tool_output_bytes: Joi.integer(gte: 256, lte: 1_000_000) |> Joi.default(16_384)
              },
              %{
                model_calls: 8,
                tool_rounds: 4,
                tool_calls: 8,
                retries: 1,
                tool_output_bytes: 16_384
              }
            )
        },
        unrecognized_keys: :error
      ),
    output_schema: Joi.object(%{state: Joi.map(), response: Joi.map()})

  flow do
    step "start_request",
      action: StartRequest,
      params: %{
        flow: %{id: "jido.ai/reasoning/react", vsn: 1},
        input: input(:input),
        instructions: input(:instructions),
        model: input(:model),
        fallback_models: input(:fallback_models),
        options: input(:options),
        prompt_cache: input(:prompt_cache),
        output_schema: input(:output_schema),
        stream: input(:stream),
        review_tools: input(:review_tools),
        tool_policy: input(:tool_policy),
        context_window: input(:context),
        max_tool_rounds: input([:limits, :tool_rounds]),
        max_tool_calls: input([:limits, :tool_calls]),
        max_model_calls: input([:limits, :model_calls]),
        max_retries: input([:limits, :retries]),
        max_elapsed_ms: input([:limits, :elapsed_ms]),
        max_input_tokens: input([:limits, :input_tokens]),
        max_output_tokens: input([:limits, :output_tokens]),
        max_total_tokens: input([:limits, :total_tokens]),
        max_total_cost: input([:limits, :total_cost]),
        max_output_chars: input([:limits, :output_chars]),
        max_tool_output_bytes: input([:limits, :tool_output_bytes])
      }

    step "input_guard",
      action: GuardInput,
      params: %{turn: result("start_request")}

    step "initialize",
      action: Initialize,
      params: %{turn: result("start_request"), guard: result("input_guard")}

    iterate "loop" do
      state(Joi.map(), initial: result("initialize"))
      action(Advance)
      params(%{state: state()})
      update(body_result())
      while(state(:done) == false)
      # One iteration for each model call at the highest limit, plus the stop.
      max_iterations(65)
    end

    invoke "continuation",
      decision: FinishLoop,
      expander: ExpandNext,
      params: %{
        state: result("loop", :state)
      }

    output result("continuation")
  end
end
