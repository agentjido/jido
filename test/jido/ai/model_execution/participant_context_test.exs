defmodule Jido.AI.ModelExecution.ParticipantContextTest do
  use Covenant.Case, component: "jido.ai.structured_calls", async: true
  @moduletag obligation: "jido.ai.structured_calls.I3"

  alias Jido.AI
  alias Jido.AI.Context
  alias Jido.Joi
  alias ReqLLM.Context, as: Messages

  test "a task alone never reads an Agent or imports an earlier ballot" do
    assert {:ok, context} = Context.compose("Review")
    assert text_sent(context) == [user: "Review"]
  end

  test "two profiles share the transcript while each call selects its own granted projection" do
    history = [Messages.user("Older statement"), Messages.user("Build passed", %{private: "ballot"})]

    for {name, latest} <- [{"Ada", "inspect the logs"}, {"Ben", "ask for a rerun"}] do
      profile = Messages.new([Messages.system(name)])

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

  test "denied reads stop the call and a profile cannot smuggle in a private transcript" do
    denied = fn context -> {:ok, %{context: context, recall: %{decision: :grant_unavailable}}} end
    assert {:error, {:recall, :grant_unavailable}} = Context.compose("Vote", recall: denied)
    assert {:error, :invalid_profile} = Context.compose("Vote", profile: Messages.new([Messages.user("private")]))
    assert {:error, :invalid_history} = Context.compose("Vote", history: [Messages.system("untrusted")])
    assert {:error, :invalid_history} = Context.compose("Vote", history: [%{text: "ballot"}])

    profile = %{Messages.new([]) | messages: [Messages.system("role") | :invalid]}
    history = [Messages.user("public") | :invalid]
    assert {:error, :invalid_profile} = Context.compose("Vote", profile: profile)
    assert {:error, :invalid_history} = Context.compose("Vote", history: history)
    assert {:error, :invalid_history} = Context.compose("Vote", history: history, history_limit: 1)
    assert {:error, :invalid_history} = Context.compose("Vote", history: history, history_limit: 0)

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

  defp text_sent(context) do
    parent = self()

    generate = fn _, request, _, _ ->
      send(
        parent,
        {:outgoing, for(message <- request.messages, do: {message.role, Enum.map_join(message.content, & &1.text)})}
      )

      {:ok, %{object: %{"vote" => "defer"}}}
    end

    assert {:ok, _} =
             AI.generate_object("offline:decision", context, Joi.object(%{vote: Joi.string()}),
               generate_object: generate
             )

    assert_received {:outgoing, messages}
    messages
  end
end
