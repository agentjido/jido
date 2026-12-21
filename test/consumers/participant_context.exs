# Run from the Jido checkout with elixir test/consumers/participant_context.exs.
# Keep the optional packages out of the library and its default test suite.
Mix.install([
  {:jido, path: Path.expand("../..", __DIR__), override: true},
  {:jido_character, "~> 1.0"},
  {:jido_memory, github: "agentjido/jido_memory", ref: "b1ec61127729289e542dd4050d7b101b20aae96d"}
])

Code.require_file("participant_history.exs", __DIR__)

defmodule ReleaseReview.Vote do
  use Jido.Action,
    name: "compose_release_vote",
    schema: Jido.Joi.object(%{task: Jido.Joi.string()})

  alias Jido.{AI, Character, Joi}
  alias Jido.Memory.Actions.RecallForModel

  @impl true
  def run(%{task: task}, context) do
    profile = Character.to_context(context.agent_state.character)

    recall = fn open ->
      Jido.Exec.run(
        RecallForModel,
        %{grant: :latest_position, where: %{visible: true}, context: open, max_evidence_bytes: 512},
        context
      )
    end

    with {:ok, prompt} <-
           AI.Context.compose(task,
             profile: profile,
             recall: recall,
             history: ReleaseReview.ParticipantHistory.messages(context.panel_session),
             history_limit: 8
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
    schema: Joi.object(%{task: Joi.string()}),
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
      schema(Joi.object(%{position: Joi.string(), ballot: Joi.string(), visible: Joi.boolean()}))
    end

    read(:latest_position, collection: :beliefs, filters: [:visible], expose: [:position], limit: 1)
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
  alias ReleaseReview.ParticipantHistory, as: History

  def verify_participant_isolation! do
    {_, first} = opened = History.open()
    {audit, reused} = History.continue(opened)
    {seed, fresh} = History.replace(audit)

    assert Enum.map(seed, &hd(&1).refs.run_id) == ["tests", "build"]
    assert History.messages(fresh) == History.messages(reused)

    for {name, position, other} <- [{"Ada", "check logs", "Ben"}, {"Ben", "rerun tests", "Ada"}] do
      profile = Character.new!(%{id: name, name: name})
      agent = Participant.instantiate!(id: name, state: %{character: profile})
      agent = remember(agent, "old", "stale")
      agent = remember(agent, "new", position)
      agent = remember(agent, "restricted", "withdrawn")
      assert Jason.encode!(request(agent, first)) =~ "withdrawn"

      # The newest record stays available for audit. The model loses access.
      agent = remember(agent, "restricted", "withdrawn", false)
      assert {:ok, %{position: "withdrawn", visible: false}} = Memory.latest(agent, :beliefs)
      messages = request(agent, fresh)
      assert messages == request(agent, reused)

      assert [
               system: profile_text,
               user: evidence,
               user: "Build status?",
               assistant: "The build passed",
               user: "Test status?",
               assistant: "Tests passed",
               user: "Cast a vote"
             ] = Enum.map(messages, &{&1.role, Enum.map_join(&1.content, fn part -> part.text end)})

      assert profile_text =~ name
      refute profile_text =~ other
      assert "Memory evidence (retrieved records):\n" <> json = evidence
      assert Jason.decode!(json) == [%{"key" => "new", "value" => %{"position" => position}}]

      refute String.contains?(Jason.encode!(messages), [
               "ballot",
               "withdrawn",
               "timeout",
               "Reject",
               "Private draft",
               "Partial answer"
             ])
    end
  end

  defp remember(agent, key, position, visible \\ true) do
    {:ok, updated} = Memory.put(agent, :beliefs, key, %{position: position, ballot: "private ballot", visible: visible})
    updated
  end

  defp request(agent, session) do
    parent = self()

    fixture = fn _, request, _, _ ->
      send(parent, {:request, request.messages})
      {:ok, %{object: %{"vote" => "defer"}}}
    end

    signal = Participant.vote_signal!(%{task: "Cast a vote"})
    opts = %{fixture: fixture, panel_session: session}
    assert {:ok, _, [%{signal: reply}]} = Participant.cmd(agent, signal, context: opts)
    assert reply.data.vote == "defer"
    assert_receive {:request, messages}, 1_000
    refute_received {:request, _}
    messages
  end

  def verify_unbound_read! do
    {:ok, open} = Jido.AI.Context.new(ReqLLM.Context.new())

    assert {:ok, %{recall: %{decision: :grant_unavailable, records: []}}} =
             Jido.Exec.run(Jido.Memory.Actions.RecallForModel, %{grant: :latest_position, context: open})
  end
end

ReleaseReview.Consumer.verify_participant_isolation!()
ReleaseReview.Consumer.verify_unbound_read!()
IO.puts("Verified Session replacement, participant isolation and denial of unbound memory reads.")
