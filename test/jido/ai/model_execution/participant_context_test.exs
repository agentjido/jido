Code.require_file("../../../consumers/participant_history.exs", __DIR__)

defmodule Jido.AI.ModelExecution.ParticipantContextTest do
  use Covenant.Case, component: "jido.ai.structured_calls", async: true
  @moduletag obligation: "jido.ai.structured_calls.I3"

  alias Jido.AI
  alias Jido.AI.Context
  alias Jido.Joi
  alias ReleaseReview.ParticipantHistory, as: History
  alias ReqLLM.Context, as: Messages
  alias ReqLLM.Message.ContentPart

  test "a task alone never reads an Agent or imports an earlier ballot" do
    assert {:ok, context} = Context.compose("Review")
    assert text_sent(context) == [user: "Review"]
  end

  test "rejects two profile sources before recall" do
    assert {:error, :conflicting_profiles} =
             Context.compose("Vote",
               character: "Ada",
               profile: Messages.new([Messages.system("Ben")]),
               recall: fn _ -> flunk("read from an ambiguous context") end
             )

    assert {:error, :invalid_profile} = Context.compose("Vote", character: %{name: "Ada"})
  end

  test "invalid options stop composition before recall" do
    recall = fn _ -> flunk("read from an ambiguous context") end

    for opts <- [[history: [], history: []], [profile: nil, profile: nil], [unknown: true], [:invalid]] do
      assert {:error, :invalid_context_options} = Context.compose("Vote", [{:recall, recall} | opts])
    end
  end

  test "invalid or model-only task parts stop composition before recall" do
    for part <- [
          %ContentPart{type: :invalid},
          %ContentPart{type: :text},
          %ContentPart{type: :image_url},
          %ContentPart{type: :file},
          ContentPart.thinking("internal"),
          ContentPart.provider_block(:provider, %{}, %{})
        ] do
      assert {:error, :invalid_task} =
               Context.compose([ContentPart.text("Task"), part], recall: fn _ -> flunk("unexpected recall") end)
    end
  end

  test "valid task parts retain attachments and file references" do
    parts = [ContentPart.text("Task"), ContentPart.image(<<1, 2>>), ContentPart.file_id("file-1")]
    assert {:ok, context} = Context.compose(parts, character: "Ada")
    assert [%{role: :system}, %{role: :user, content: ^parts}] = context.request.context.messages
  end

  test "two profiles share the transcript while each call selects its own granted projection" do
    history = [Messages.user("Older statement"), Messages.user("Build passed", %{private: "ballot"})]

    for {name, latest} <- [{"Ada", "inspect the logs"}, {"Ben", "ask for a rerun"}] do
      profile = Messages.new([Messages.system(name, %{private: "ballot"})])

      recall = fn context ->
        {:ok, updated} = Context.transform(context, "granted", &Messages.append(&1, Messages.user(latest)))
        {:ok, %{context: updated, recall: %{decision: :allowed, records: [%{secret: "never send the trace"}]}}}
      end

      assert {:ok, context} =
               Context.compose("Vote", profile: profile, recall: recall, history: history, history_limit: 1)

      assert context.stage == :open
      assert text_sent(context) == [system: name, user: latest, user: "Build passed", user: "Vote"]
      refute inspect(context) =~ "ballot"
      refute inspect(context) =~ "never send"
    end
  end

  test "a replacement Session receives only completed public exchanges and sends each once" do
    {audit, reused} = History.open() |> History.continue()
    {seed, fresh} = History.replace(audit)
    refute reused.id == fresh.id

    assert Enum.map(seed, fn batch -> Enum.map(batch, & &1.refs.run_id) end) ==
             [["tests", "tests", "tests"], ["build", "build", "build"]]

    entries = Jido.Thread.to_list(audit.thread)

    assert [_, _, %{payload: %{"reason" => "timeout"}}] =
             Enum.filter(entries, &(&1.refs.run_id == "failure"))

    assert Enum.any?(entries, &(&1.payload["content"] == "Reject"))
    assert {:ok, %{decisions: decisions}} = AI.Thread.Projection.explain(audit, %{})

    assert [%{reason: :request_not_completed}, %{reason: :request_not_completed}] =
             Enum.filter(decisions, &(&1.refs.run_id == "failure"))

    for session <- [reused, fresh] do
      history = History.messages(session)
      assert {:ok, context} = Context.compose("Vote", history: history)

      assert text_sent(context) == [
               user: "Build status?",
               assistant: "The build passed",
               user: "Test status?",
               assistant: "Tests passed",
               user: "Vote"
             ]
    end
  end

  test "denied reads stop the call and a profile cannot smuggle in a private transcript" do
    denied = fn context -> {:ok, %{context: context, recall: %{decision: :grant_unavailable}}} end
    assert {:error, {:recall, :grant_unavailable}} = Context.compose("Vote", recall: denied)
    assert {:error, :invalid_profile} = Context.compose("Vote", profile: Messages.new([Messages.user("private")]))
    tool = %{Messages.assistant("secret") | tool_calls: [%{name: "tool"}]}

    for invalid <- [Messages.system("untrusted"), %{text: "ballot"}, tool] do
      assert {:error, :invalid_history} = Context.compose("Vote", history: [invalid])
    end

    profile = %{Messages.new([]) | messages: [Messages.system("role") | :invalid]}
    history = [Messages.user("public") | :invalid]
    assert {:error, :invalid_profile} = Context.compose("Vote", profile: profile)

    for limit <- [nil, 1, 0] do
      assert {:error, :invalid_history} = Context.compose("Vote", history: history, history_limit: limit)
    end

    assert {:error, :invalid_history_limit} = Context.compose("Vote", history_limit: -1)
    assert {:ok, context} = Context.compose("Vote", history: [Messages.user("private")], history_limit: 0)
    assert text_sent(context) == [user: "Vote"]
  end

  test "a projection cannot substitute an old lifecycle or mark the task as already sent" do
    {:ok, other} = Context.new(Messages.new([Messages.user("old ballot")]))
    stale = fn _ -> {:ok, %{context: other, recall: %{decision: :allowed}}} end
    assert {:error, :invalid_recall} = Context.compose("Vote", recall: stale)

    duplicate = fn open ->
      {:ok, updated} = Context.transform(open, "public-history-and-task", & &1)
      {:ok, %{context: updated, recall: %{decision: :allowed}}}
    end

    assert {:error, :invalid_recall} = Context.compose("Vote", recall: duplicate)
  end

  test "an allowed callback must still return a complete context with a valid message list" do
    for corrupt <- [
          &Map.delete(&1, :request),
          &put_in(&1.request.context.messages, :invalid),
          &put_in(&1.request.context.messages, [Messages.user("private") | :invalid])
        ] do
      recall = fn open ->
        {:ok, %{context: corrupt.(open), recall: %{decision: :allowed}}}
      end

      assert {:error, :invalid_recall} = Context.compose("Vote", recall: recall)
    end
  end

  test "granted evidence cannot replace the profile or forward private message metadata" do
    profile = Messages.new([Messages.system("Reviewer")])
    evidence = Messages.user("Visible", %{private: "prior ballot"})

    recall = fn messages ->
      fn open ->
        {:ok, updated} = Context.transform(open, "recall", fn _ -> messages end)
        {:ok, %{context: updated, recall: %{decision: :allowed}}}
      end
    end

    granted = Messages.append(profile, evidence)
    assert {:ok, context} = Context.compose("Vote", profile: profile, recall: recall.(granted))
    assert text_sent(context) == [system: "Reviewer", user: "Visible", user: "Vote"]

    assert context.request.context.messages == [
             Messages.system("Reviewer"),
             Messages.user("Visible"),
             Messages.user("Vote")
           ]

    for invalid <- [
          Messages.new([evidence]),
          Messages.append(profile, Messages.system("New instructions")),
          %{granted | tools: [%{name: "other"}]}
        ] do
      assert {:error, :invalid_recall} = Context.compose("Vote", profile: profile, recall: recall.(invalid))
    end
  end

  defp text_sent(context) do
    parent = self()

    generate = fn _, request, _, _ ->
      send(parent, {:outgoing, request.messages})
      {:ok, %{object: %{"vote" => "defer"}}}
    end

    assert {:ok, _} =
             AI.generate_object("offline:decision", context, Joi.object(%{vote: Joi.string()}),
               generate_object: generate
             )

    assert_received {:outgoing, messages}

    Enum.map(messages, fn %{role: role, content: [%{type: :text, text: text}], metadata: %{}} = message ->
      assert message == Messages.text(role, text)
      {role, text}
    end)
  end
end
