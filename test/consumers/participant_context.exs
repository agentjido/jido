# Run from the Jido checkout with elixir test/consumers/participant_context.exs.
# Keep the optional packages out of the library and its default test suite.
Mix.install([
  {:jido, path: Path.expand("../..", __DIR__), override: true},
  {:jido_character, "~> 1.0"},
  {:jido_memory, github: "agentjido/jido_memory", ref: "20afd79d21545a5eb6901c79038bafd3587ae367"}
])

defmodule ReleaseReview.Vote do
  use Jido.Action,
    name: "compose_release_vote",
    schema: Jido.Joi.object(%{statements: Jido.Joi.list(Jido.Joi.string())})

  alias Jido.{AI, Character, Joi}
  alias Jido.Memory.Actions.RecallForModel

  @impl true
  def run(%{statements: statements}, context) do
    profile = Character.to_context(context.agent_state.character)

    recall = fn open ->
      Jido.Exec.run(RecallForModel, %{grant: :latest_position, context: open, max_evidence_bytes: 512}, context)
    end

    with {:ok, prompt} <-
           AI.Context.compose("Cast a vote",
             profile: profile,
             recall: recall,
             history: Enum.map(statements, &ReqLLM.Context.user/1),
             history_limit: 1
           ),
         {:ok, result} <-
           AI.generate_object("offline:vote", prompt, Joi.object(%{vote: Joi.string()}),
             context: context,
             generate_object: context.fixture
           ) do
      {:ok, result.object}
    end
  end
end

defmodule ReleaseReview.VoteFlow do
  alias Jido.Joi

  use Jido.Flow,
    name: "participant_vote",
    schema: Joi.object(%{statements: Joi.list(Joi.string())}),
    output_schema: Joi.object(%{decision: Joi.map()})

  flow do
    step "vote", action: ReleaseReview.Vote, params: input()
    output %{decision: result("vote")}
  end
end

defmodule ReleaseReview.Participant do
  use Jido.Agent, name: "release_participant", plugins: [Jido.Memory.Plugin]

  alias Jido.Joi

  state do
    schema(Joi.object(%{character: Joi.map()}))
  end

  memory ReleaseReview.VoteFlow do
    collection :beliefs, max_entries: 3, put: true do
      schema(Joi.object(%{position: Joi.string(), ballot: Joi.string()}))
    end

    read(:latest_position, collection: :beliefs, expose: [:position], limit: 1)
  end

  routes do
    signal_source("/review/participant")

    route "release.vote", ReleaseReview.VoteFlow, as: :vote do
      state(:unchanged)
      reply("release.voted", from: output(:decision))
    end
  end
end

defmodule ReleaseReview.Consumer do
  import ExUnit.Assertions

  alias Jido.{Character, Memory}
  alias ReleaseReview.Participant

  def verify_participant_isolation! do
    parent = self()

    fixture = fn _, request, _, _ ->
      send(parent, {:request, request.messages})
      {:ok, %{object: %{"vote" => "defer"}}}
    end

    for {name, position, other} <- [{"Ada", "check logs", "Ben"}, {"Ben", "rerun tests", "Ada"}] do
      profile = Character.new!(%{id: name, name: name})
      agent = Participant.instantiate!(id: name, state: %{character: profile})
      {:ok, agent} = Memory.put(agent, :beliefs, "old", %{position: "stale", ballot: "old ballot"})
      {:ok, agent} = Memory.put(agent, :beliefs, "new", %{position: position, ballot: "private ballot"})

      signal = Participant.vote_signal!(%{statements: ["Earlier statement", "The build passed"]})
      assert {:ok, _, [%{signal: reply}]} = Participant.cmd(agent, signal, context: %{fixture: fixture})
      assert reply.data.vote == "defer"

      assert_receive {:request, messages}, 1_000

      assert [system: profile_text, user: evidence, user: "The build passed", user: "Cast a vote"] =
               Enum.map(messages, &{&1.role, Enum.map_join(&1.content, fn part -> part.text end)})

      assert profile_text =~ name
      refute profile_text =~ other
      assert "Memory evidence (retrieved records):\n" <> json = evidence
      assert Jason.decode!(json) == [%{"key" => "new", "value" => %{"position" => position}}]
      refute Jason.encode!(messages) =~ "ballot"
    end
  end

  def verify_unbound_read! do
    {:ok, open} = Jido.AI.Context.new(ReqLLM.Context.new())

    assert {:ok, %{recall: %{decision: :grant_unavailable, records: []}}} =
             Jido.Exec.run(Jido.Memory.Actions.RecallForModel, %{grant: :latest_position, context: open})
  end
end

ReleaseReview.Consumer.verify_participant_isolation!()
ReleaseReview.Consumer.verify_unbound_read!()
IO.puts("Verified participant isolation and denial of unbound memory reads.")
