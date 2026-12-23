defmodule Jido.AI do
  @moduledoc """
  AI Agent authoring and reasoning Flows for Jido.

  `use Jido.AI.Agent` defines a normal Jido Agent with one required root
  reasoning Flow:

      defmodule MyAgent do
        use Jido.AI.Agent, name: "my_agent"

        ai do
          reasoning Jido.AI.Reasoning.ReAct
        end
      end

  The Agent owns the runtime boundary. The reasoning Flow is the direct target
  of its request route. Jido AI does not add a hidden orchestration pipeline.

  Flow components define the control behavior. The canonical ReAct recipe uses one
  shared Invoke expander for model, review, tool, and terminal decisions. A
  Flow Parallel component executes validated tool calls as separate Action
  nodes and joins their ordered results.

  Applications define their own Agent modules. Run the
  [Graph-First AI Agents](graph-first-ai-agents.html) Livebook for a complete
  example.

  Select the Chain of Thought graph when one model call should return a
  variable-length numbered reasoning chain and a marked conclusion:

      ai do
        reasoning Jido.AI.Reasoning.ChainOfThought
      end

  The parsed steps are result data. The full model response enters the
  conversation as the assistant message.
  """

  @doc """
  Ask for one object from an Action or ordinary Elixir code.

  Supply a field-based Joi object. The returned object uses the keys and
  defaults you declared. Validation rejects extra fields and invalid values.
  The result also contains normalized usage. Provider errors pass through.

      schema = Jido.Joi.object(%{verdict: Jido.Joi.enum(["yes", "no", "undecided"])})
      Jido.AI.generate_object(model, "Vote on the change", schema, context: context)

  Pass the Action context in `:context` to use its configured inference client.
  For an offline test, supply only `:generate_object`, a function of model,
  normalized ReqLLM context, JSON Schema and options. Return
  `{:ok, %{object: object, usage: usage}}` or `{:error, reason}`.
  For an explicit recording or offline replay, pass `recording: {session, id}`
  from `Jido.Plugin.InferenceRecording`. Supply each option once. Duplicate keys
  return `{:error, :invalid_req_llm_options}` before inference. Other options pass
  to the client with strict output validation.
  """
  @spec generate_object(
          ReqLLM.generation_model_input(),
          ReqLLM.Context.prompt() | Jido.AI.Context.t(),
          Jido.Joi.schema(),
          keyword()
        ) ::
          {:ok, %{object: map(), usage: map()}} | {:error, term()}
  defdelegate generate_object(model, messages, schema, opts \\ []), to: Jido.AI.StructuredOutput
end
