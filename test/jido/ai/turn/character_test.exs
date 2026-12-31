defmodule Jido.AI.Turn.CharacterTest do
  use Covenant.Case, component: "jido.ai.turn", async: false
  @moduletag obligation: "jido.ai.turn.I8"
  import Mimic
  import Jido.Test.AI.ReActRuntime

  alias Jido.AI.Thread.Projection
  alias Jido.{Character, Session}

  defmodule Researcher do
    use Jido.AI.Agent, name: "character_researcher"
    use Jido.Character.DSL

    character do
      name "Ada"
      instruction "Cite sources."
    end

    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        model "openai:gpt-4o-mini"
        instructions "Answer briefly."
      end

      tools do
        action Jido.Test.AI.Tools.Add
      end
    end
  end

  setup :set_mimic_global
  setup :verify_on_exit!

  test "a tool round keeps the current multimodal task and its exchange intact" do
    expect(ReqLLM, :generate_text, 2, fn model, context, _options ->
      [_, profile, task | exchange] = context.messages
      assert message_text(profile) =~ "Ada"
      assert [%{type: :text, text: "Count"}, %{type: :image_url}] = task.content

      case exchange do
        [] ->
          tool = ReqLLM.ToolCall.new("count", "add", ~s({"left":2,"right":3}))
          {:ok, tool_response(model, context, [tool], "tool-call")}

        [%{role: :assistant, tool_calls: [_]}, %{role: :tool, tool_call_id: "count"}] ->
          {:ok, response(model, context, "Five", "answer")}
      end
    end)

    agent = Researcher.instantiate!(id: "tool-round")

    input = [
      %{type: :text, text: "Count"},
      %{type: :image_url, url: "data:image/png;base64,iVBORw0KGgo=", media_type: "image/png"}
    ]

    assert {:ok, %{output: "Five", tool_calls: 1}, next} = run_as(Researcher, agent, %{input: input})

    expect(ReqLLM, :generate_text, fn model, context, _options ->
      [_, _, question, answer, task] = context.messages
      assert [%{type: :text, text: "Count"}] = question.content
      assert message_text(answer) == "Five"
      assert message_text(task) == "Again"
      {:ok, response(model, context, "Five", "repeat")}
    end)

    assert {:ok, _, _} = run_as(Researcher, next, %{input: "Again"})
  end

  test "a caller can publish a completed exchange without exposing unmarked entries" do
    parent = self()

    expect(ReqLLM, :generate_text, 3, fn model, context, _options ->
      send(parent, {:history, Enum.map(Enum.drop(context.messages, 2), &message_text/1)})
      {:ok, response(model, context, "Ready", "reply")}
    end)

    agent = Researcher.instantiate!(id: "caller")
    session = Session.new(id: "caller-session")
    opts = fn session -> [context: %{jido_ai_session: Session.encode(session)}] end
    assert {:ok, reply, _} = run_as(Researcher, agent, %{input: "First"}, opts.(session))
    assert_received {:history, ["First"]}

    entries =
      Enum.map(reply.session_entries, fn encoded ->
        assert {:ok, entry} = Jido.Thread.Entry.decode(encoded)
        entry
      end)

    private = Session.append(session, entries)
    assert {:ok, _, _} = run_as(Researcher, agent, %{input: "Next"}, opts.(private))
    assert_received {:history, ["Next"]}

    reviewed =
      Enum.map(entries, fn
        %{kind: :ai_message} = entry -> %{entry | refs: Map.put(entry.refs, :audience, :public)}
        entry -> entry
      end)

    public = Session.append(session, reviewed)
    assert {:ok, _, _} = run_as(Researcher, agent, %{input: "Last"}, opts.(public))
    assert_received {:history, ["First", "Ready", "Last"]}
  end

  test "a fresh profile and public history appear once, including after Session replacement" do
    parent = self()

    expect(ReqLLM, :generate_text, 4, fn model, context, _options ->
      send(parent, {:sent, Enum.map(context.messages, &{&1.role, message_text(&1)})})
      {:ok, response(model, context, "Ready.", "fixture")}
    end)

    first = Researcher.instantiate!(id: "first")

    second =
      Researcher.instantiate!(
        id: "second",
        state: %{character: Character.new!(%{name: "Ben", knowledge: [%{content: "secret"}]})}
      )

    assert {:ok, _, next} = run_as(Researcher, first, %{input: "First"})
    assert_received {:sent, [system: "Answer briefly.", system: ada, user: "First"]}
    assert ada =~ "Ada"
    assert ada =~ "Cite sources."
    refute inspect(next.state.session) =~ "Cite sources."

    edit = Researcher.character_update_signal!(%{version: 1, changes: %{name: "Grace"}})
    assert {:ok, changed, []} = Researcher.cmd(next, edit, context: %{allow_character_change: true})
    assert {:ok, _, _} = run_as(Researcher, changed, %{input: "Again"})
    assert_received {:sent, [system: _, system: grace, user: "First", assistant: "Ready.", user: "Again"]}
    assert grace =~ "Grace"
    refute grace =~ "Ada"

    session = Session.new(id: "replacement")
    {:ok, session} = Projection.append(session, %{role: :user, content: "hidden"}, %{audience: :private})
    {:ok, session} = Projection.append(session, %{role: :user, content: "unmarked"}, %{})

    {:ok, session} =
      Projection.append(session, %{role: :user, content: "conflict"}, %{"audience" => "private", audience: :public})

    {:ok, session} = Projection.append(session, %{role: :user, content: "shared"}, %{audience: :public})
    opts = [context: %{jido_ai_session: Session.encode(session)}]
    assert {:ok, _, _} = run_as(Researcher, changed, %{input: "Last"}, opts)
    assert_received {:sent, [system: _, system: ^grace, user: "shared", user: "Last"]}
    assert {:ok, _, _} = run_as(Researcher, second, %{input: "Last"}, opts)
    assert_received {:sent, [system: _, system: ben, user: "shared", user: "Last"]}
    assert ben =~ "Ben"
    refute String.contains?(ben, ["secret", "Ada", "Grace"])
  end
end
