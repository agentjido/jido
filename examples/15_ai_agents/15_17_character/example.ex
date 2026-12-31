defmodule Jido.Examples.AI.Researcher do
  @moduledoc "Answer research questions with a configured persona."

  use Jido.AI.Agent, name: "character_researcher_example"
  use Jido.Character.DSL

  character do
    name "Ada"

    identity do
      role "Research scientist"
    end

    personality do
      trait "curious", intensity: 0.9
      value "Accuracy"
    end

    voice do
      style "Concise"
    end

    instruction "Cite the evidence for each claim."
  end

  ai do
    reasoning Jido.AI.Reasoning.ReAct do
      model "openai:gpt-4o-mini"
      instructions "Answer the question."

      limits do
        model_calls 1
        retries 0
        tool_rounds 0
        elapsed_ms(5_000)
      end
    end
  end
end
