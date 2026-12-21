defmodule Jido.Examples.ReleaseReview.Evidence do
  @moduledoc "Trace each accepted belief to one original release record."
  alias Jido.{Agent, Joi}
  alias Jido.Flow.Builder, as: Flow
  alias Jido.Flow.Ref

  defmodule Reviewer do
    use Jido.Agent, name: "release_evidence_reviewer"

    state do
      schema Joi.object(%{
               evidence: Joi.map(),
               beliefs: Joi.map() |> Joi.default(%{}),
               statements: Joi.list(Joi.map()) |> Joi.default([]),
               unsupported: Joi.integer() |> Joi.default(0)
             })
    end

    routes do
      signal_source "/examples/release/evidence"

      route "release.evidence.claim", as: :consider do
        action claim,
          schema: Joi.object(%{speaker: Joi.string(), text: Joi.string(), source: Joi.string()}),
          context: context do
          state = context.agent_state
          next = %{state | statements: state.statements ++ [claim]}

          if Map.fetch(state.evidence, claim.source) == {:ok, claim.text} do
            {:ok, %{next | beliefs: Map.put(next.beliefs, claim.text, claim.source)}}
          else
            {:ok, %{next | unsupported: next.unsupported + 1}}
          end
        end
      end
    end
  end

  defmodule Consider do
    use Jido.Action,
      name: "release_check_source",
      schema: Joi.object(%{acc: Joi.map(), item: Joi.map()})

    @impl true
    def run(%{acc: %{reviewer: reviewer}, item: claim}, _) do
      with {:ok, signal} <- Reviewer.consider_signal(claim),
           {:ok, next, []} <- Agent.cmd(reviewer, signal, []) do
        {:ok, %{reviewer: next}}
      end
    end
  end

  def review(records, claims) do
    reviewer = Reviewer.instantiate!(id: "release-reviewer", state: %{evidence: records})

    flow =
      Flow.new("review_sources")
      |> Flow.reduce(:checks, Consider, over: :claims, initial: %{reviewer: Ref.input(:reviewer)})
      |> Flow.output(Ref.result(:checks))
      |> Flow.build!()

    with {:ok, %{reviewer: updated}} <- Jido.Exec.run(flow, %{reviewer: reviewer, claims: claims}) do
      {:ok, updated.state}
    end
  end
end
