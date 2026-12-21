defmodule Jido.Examples.ModelResilience.SharedBudget do
  @moduledoc "Run one batch of release reviews against the same inference budget."
  alias Jido.Plugin.InferenceBudget, as: Budget
  alias Jido.Examples.ModelResilience.ScriptedInferenceClient
  alias Jido.Joi

  use Jido.Flow,
    name: "release_review_batch",
    schema: Joi.object(%{requests: Joi.list(Joi.map())})

  defmodule ResilientAgent do
    use Jido.AI.Agent, name: "budgeted_reviewer", plugins: [Jido.Plugin.InferenceBudget]

    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        model "offline:ok"

        limits do
          model_calls 4
          retries 1
        end
      end
    end
  end

  defmodule Ask do
    @moduledoc "Keep an operation ID with each result, including a budget stop."
    use Jido.Action,
      name: "review_release_request",
      schema: Joi.object(%{id: Joi.string(), request: Joi.map()})

    @impl true
    def run(%{id: id, request: request}, context) do
      agent = ResilientAgent.instantiate!(id: id)
      signal = ResilientAgent.request_signal!(request)
      services = Map.take(context, [:jido_ai_inference_client, :jido_ai_budget])

      with {:ok, _, [%Jido.Agent.Directive.Reply{signal: reply}]} <-
             ResilientAgent.cmd(agent, signal, context: services) do
        result = Map.take(reply.data, [:status, :reason_code, :model_calls, :retries, :model, :usage])
        {:ok, Map.put(result, :id, id)}
      end
    end
  end

  flow do
    map "reviews", collection: input(:requests), action: Ask, params: item()
    output %{reviews: result("reviews")}
  end

  def run(requests, limits) do
    Budget.with_run(limits, fn context ->
      context = Map.put(context, :jido_ai_inference_client, ScriptedInferenceClient)
      Jido.Exec.run(__MODULE__, %{requests: requests}, context, deadline_ms: 30_000)
    end)
  end

  def schedule(panel, frequency) do
    statements = for speaker <- panel, do: request("speak-#{speaker}")

    updates =
      for trigger <- triggers(panel, frequency), reviewer <- panel do
        request("review-#{trigger}-#{reviewer}")
      end

    votes = for reviewer <- panel, do: request("vote-#{reviewer}")
    statements ++ updates ++ votes
  end

  defp triggers(panel, :per_statement), do: panel
  defp triggers(_panel, :per_round), do: ["round"]

  defp request(id), do: %{id: id, request: %{input: "Review release evidence for #{id}"}}
end
