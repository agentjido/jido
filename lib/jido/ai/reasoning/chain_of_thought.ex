defmodule Jido.AI.Reasoning.ChainOfThought do
  @moduledoc """
  The canonical graph-first Chain of Thought reasoning recipe.

  The model produces a variable number of ordered reasoning steps and one
  conclusion in a single structured model call. It does not expose or depend
  on provider-hidden reasoning state.

  This recipe does not execute tools. Use `Jido.AI.Reasoning.ReAct` when the
  model must select and run Agent tools.
  """

  alias Jido.AI.Reasoning.Actions.{DecideInput, ExpandDecision, FinalizeTurn, GuardInput, StartRequest}

  @default_instructions """
  You are a helpful AI assistant that thinks through problems step by step.
  Return an ordered list of clear reasoning steps and one concise conclusion.
  """

  use Jido.Flow,
    id: "jido.ai/reasoning/chain-of-thought",
    vsn: 1,
    name: "jido_ai_reasoning_chain_of_thought",
    description: "A variable-length numbered reasoning chain and conclusion graph",
    schema:
      Zoi.object(
        %{
          input: Zoi.union([Zoi.string(), Zoi.list(Zoi.map(unrecognized_keys: :preserve))]),
          instructions: Zoi.string() |> Zoi.default(@default_instructions),
          model: Zoi.string() |> Zoi.default("openai:gpt-4o-mini"),
          options:
            Jido.AI.ModelOptions.schema()
            |> Zoi.default(%{max_tokens: 512, receive_timeout: 30_000, temperature: 0.0}),
          prompt_cache:
            Zoi.object(
              %{
                enabled: Zoi.boolean() |> Zoi.default(false),
                ttl:
                  Zoi.union([Zoi.string(), Zoi.integer(gte: 0)])
                  |> Zoi.optional()
              },
              unrecognized_keys: :error
            )
            |> Zoi.default(%{enabled: false}),
          context:
            Zoi.object(
              %{
                max_messages: Zoi.integer(gte: 1, lte: 512) |> Zoi.default(64),
                max_bytes: Zoi.integer(gte: 1_024, lte: 2_000_000) |> Zoi.default(200_000)
              },
              unrecognized_keys: :error
            )
            |> Zoi.default(%{max_messages: 64, max_bytes: 200_000}),
          limits:
            Zoi.object(
              %{
                elapsed_ms: Zoi.integer(gte: 1, lte: 3_600_000) |> Zoi.default(120_000),
                input_tokens: Zoi.integer(gte: 1) |> Zoi.nullable() |> Zoi.default(nil),
                output_tokens: Zoi.integer(gte: 1) |> Zoi.nullable() |> Zoi.default(nil),
                total_tokens: Zoi.integer(gte: 1) |> Zoi.nullable() |> Zoi.default(nil),
                total_cost: Zoi.number(gte: 0) |> Zoi.nullable() |> Zoi.default(nil),
                output_chars: Zoi.integer(gte: 1, lte: 1_000_000) |> Zoi.default(32_000)
              },
              unrecognized_keys: :error
            )
            |> Zoi.default(%{
              elapsed_ms: 120_000,
              input_tokens: nil,
              output_tokens: nil,
              total_tokens: nil,
              total_cost: nil,
              output_chars: 32_000
            })
        },
        unrecognized_keys: :error
      ),
    output_schema:
      Zoi.object(%{state: Zoi.map(unrecognized_keys: :preserve), response: Zoi.map(unrecognized_keys: :preserve)},
        unrecognized_keys: :preserve
      )

  @doc "Returns the default Chain of Thought instructions."
  @spec default_instructions() :: String.t()
  def default_instructions, do: @default_instructions

  flow do
    step "start_request",
      action: StartRequest,
      params: %{
        flow: %{id: "jido.ai/reasoning/chain-of-thought", vsn: 1},
        input: input(:input),
        instructions: input(:instructions),
        model: input(:model),
        fallback_models: [],
        options: input(:options),
        output_schema: %{
          "type" => "object",
          "properties" => %{
            "steps" => %{
              "type" => "array",
              "minItems" => 1,
              "items" => %{
                "type" => "object",
                "properties" => %{
                  "number" => %{"type" => "integer"},
                  "content" => %{"type" => "string", "minLength" => 1}
                },
                "required" => ["number", "content"],
                "additionalProperties" => false
              }
            },
            "conclusion" => %{"type" => "string", "minLength" => 1}
          },
          "required" => ["steps", "conclusion"],
          "additionalProperties" => false
        },
        prompt_cache: input(:prompt_cache),
        context_window: input(:context),
        max_model_calls: 1,
        max_retries: 0,
        max_elapsed_ms: input([:limits, :elapsed_ms]),
        max_input_tokens: input([:limits, :input_tokens]),
        max_output_tokens: input([:limits, :output_tokens]),
        max_total_tokens: input([:limits, :total_tokens]),
        max_total_cost: input([:limits, :total_cost]),
        max_output_chars: input([:limits, :output_chars])
      }

    step "input_guard",
      action: GuardInput,
      params: %{turn: result("start_request")}

    invoke "reason",
      decision: DecideInput,
      expander: ExpandDecision,
      params: %{
        turn: result("start_request"),
        guard: result("input_guard"),
        target: value(Jido.AI.Reasoning.ChainOfThought.ModelRound)
      }

    step "finalize",
      action: FinalizeTurn,
      params: %{outcome: result("reason")}

    output result("finalize")
  end
end
