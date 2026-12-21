defmodule Jido.Examples.AI.StructuredOutput.Agent do
  @moduledoc "An AI Agent with a strict structured response contract."

  alias Jido.Joi

  @answer_schema Joi.to_json_schema(
                   Joi.object(
                     %{answer: Joi.string(), confidence: Joi.number() |> Joi.min(0) |> Joi.max(1)},
                     unrecognized_keys: :error
                   )
                 )

  use Jido.AI.Agent, name: "structured_output_example"

  ai do
    reasoning Jido.AI.Reasoning.ReAct do
      model "openai:gpt-4o-mini"
      instructions "Return a concise assessment."

      output_schema(@answer_schema)
    end
  end

  @doc "Returns the JSON Schema supplied to the model and output validator."
  def answer_schema, do: explain().defaults.output_schema
end
