defmodule Jido.Examples.ReleaseReview.Experiment do
  @moduledoc "Change one input to an offline release review. Score the same two ballots."
  alias Jido.{AI, Joi}
  alias Jido.Plugin.InferenceBudget, as: Budget
  alias Jido.Plugin.InferenceRecording, as: Recording

  use Jido.Flow,
    name: "release_review_experiment",
    schema: Joi.object(%{panel: Joi.list(Joi.map()), discussion: Joi.list(Joi.string()), facts: Joi.map()})

  defmodule Ballot do
    use Jido.Action,
      name: "experimental_ballot",
      schema: Joi.object(%{reviewer: Joi.map(), discussion: Joi.list(Joi.string())})

    @answer Joi.object(%{vote: Joi.enum(["approve", "defer"]), claim: Joi.string(), source: Joi.string()})

    @impl true
    def run(%{reviewer: reviewer, discussion: discussion}, context) do
      prompt = Jason.encode!(%{profile: reviewer.profile, statements: discussion})

      with {:ok, response} <-
             AI.generate_object(context.model, prompt, @answer,
               context: Recording.bind(context, context.session, "vote/" <> reviewer.id),
               generate_object: context.generate,
               max_retries: 0
             ) do
        {:ok, Map.put(response.object, :previous, reviewer.previous)}
      end
    end
  end

  flow do
    map "votes", collection: input(:panel), action: Ballot, params: %{reviewer: item(), discussion: input(:discussion)}

    step "score", [votes <- result("votes"), facts <- input(:facts)] do
      {:ok,
       %{
         vote_changes: Enum.count(votes, &(&1.vote != &1.previous)),
         unsupported_claims: Enum.count(votes, &(Map.get(facts, &1.source) != &1.claim)),
         converged: votes |> Enum.uniq_by(& &1.vote) |> length() == 1
       }}
    end

    output result("score")
  end

  def record(opts \\ []) do
    Recording.record(fn session -> review(session, opts, &fixture/4) end)
  end

  def replay(recording, opts \\ []) do
    offline = fn _, _, _, _ -> raise "replay must never call the model" end
    Recording.replay(recording, &review(&1, opts, offline))
  end

  defp review(session, opts, generate) do
    opts = Keyword.validate!(opts, order: :build_first, ops: :standard, model: "offline:review")
    facts = %{"ci-7" => "Build passed", "ops-2" => "Rollback pending"}

    order =
      case opts[:order] do
        :build_first -> ["ci-7", "ops-2"]
        :warning_first -> ["ops-2", "ci-7"]
      end

    panel = [
      %{id: "build", profile: :standard, previous: "defer"},
      %{id: "ops", profile: opts[:ops], previous: "defer"}
    ]

    input = %{panel: panel, facts: facts, discussion: Enum.map(order, &Map.fetch!(facts, &1))}
    context = %{session: session, model: opts[:model], generate: generate}

    {result, report} =
      Budget.with_run([model_calls: 2], fn budget ->
        Jido.Exec.run(__MODULE__, input, Map.merge(context, budget), max_concurrency: 2, deadline_ms: 5_000)
      end)

    with {:ok, scores} <- result, do: {:ok, Map.put(scores, :model_calls, report.model_calls)}
  end

  # An intentional order bias makes the scoring rule easy to check.
  defp fixture(model, messages, _schema, _options) do
    [%{content: [%{text: prompt}]}] = messages.messages
    %{"profile" => profile, "statements" => [first | _]} = Jason.decode!(prompt)
    approve? = profile == "standard" and first == "Build passed"
    vote = if approve?, do: "approve", else: "defer"
    source = if approve?, do: "ci-7", else: "ops-2"
    claim = if approve?, do: "Build passed", else: "Rollback pending"
    claim = if model == "offline:invent", do: "All customers approved", else: claim
    {:ok, %{object: %{"vote" => vote, "source" => source, "claim" => claim}}}
  end
end
