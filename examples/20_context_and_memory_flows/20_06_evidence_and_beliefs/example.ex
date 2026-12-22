defmodule Jido.Examples.ReleaseReview.Evidence do
  @moduledoc "Trace each accepted belief to one original release record."
  alias Jido.{Agent, Joi}
  alias Jido.Flow.Builder, as: Flow
  alias Jido.Flow.Ref

  defmodule Reviewer do
    use Jido.Agent, name: "release_evidence_reviewer"

    state do
      schema Joi.object(%{
               evidence: Joi.map(Joi.string(), Joi.string()),
               beliefs: Joi.map() |> Joi.default(%{}),
               statements: Joi.list(Joi.map()) |> Joi.default([]),
               unsupported: Joi.integer() |> Joi.default(0)
             })
    end

    routes do
      signal_source "/examples/release/evidence"

      route "release.evidence.claim", as: :consider do
        action claim,
          schema:
            Joi.object(
              %{
                speaker: Joi.string(),
                text: Joi.string() |> Joi.min(1),
                source: Joi.string(),
                quote: Joi.string() |> Joi.min(1) |> Joi.optional()
              },
              unrecognized_keys: :error
            ),
          context: context do
          state = context.agent_state
          statement = cite(claim, state.evidence)
          next = %{state | statements: state.statements ++ [statement]}

          if match?(%{citation: %{kind: :quote}}, statement) do
            {:ok, %{next | beliefs: Map.put(next.beliefs, claim.text, claim.source)}}
          else
            {:ok, %{next | unsupported: next.unsupported + 1}}
          end
        end
      end
    end

    defp cite(claim, evidence) do
      quote = Map.get(claim, :quote, claim.text)

      with {:ok, shown} <- Map.fetch(evidence, claim.source),
           true <- String.trim(quote) != "",
           {start, length} <- :binary.match(shown, quote) do
        kind = if claim.text == quote, do: :quote, else: :inference
        Map.put(claim, :citation, %{kind: kind, byte_start: start, byte_length: length})
      else
        _ -> claim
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

  @doc "Give the panel only the selected source prefixes. Each limit counts graphemes."
  def visible_sources(records, limits) do
    for {id, limit} <- limits, is_integer(limit) and limit > 0, is_map_key(records, id), into: %{} do
      {id, String.slice(records[id], 0, limit)}
    end
  end

  def review(visible, claims) do
    reviewer = Reviewer.instantiate!(id: "release-reviewer", state: %{evidence: visible})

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
