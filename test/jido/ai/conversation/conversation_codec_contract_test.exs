defmodule Jido.AI.Conversation.CodecContractTest do
  use Covenant.Case, component: "jido.ai.conversation", async: true

  alias Jido.AI.Thread.Projection
  alias Jido.{Session, Thread}

  @tag obligation: ["jido.ai.conversation.I1", "jido.ai.conversation.I2"]
  test "projection rejects invalid sessions and malformed portable messages" do
    session = Session.new(id: "projection-invalid", now: 1)

    assert {:error, :invalid_context} = Projection.context(:invalid, %{})
    assert {:error, :invalid_context} = Projection.context(session, :invalid)
    assert {:error, :invalid_context} = Projection.project(:invalid, %{})
    assert {:error, :invalid_context} = Projection.project(session, :invalid)
    assert {:error, :invalid_context} = Projection.explain(:invalid, %{})
    assert Projection.breakpoint(session) == nil

    assert {:error, :invalid_message} = Projection.append(session, %{role: :unknown, content: "bad"})

    assert {:error, :invalid_message} =
             Projection.append(session, %{role: :assistant, content: "", tool_calls: :invalid})

    assert {:error, :invalid_message} =
             Projection.append(session, %{
               role: :assistant,
               content: "",
               tool_calls: [%{id: "", name: "tool", arguments: %{}}]
             })

    malformed =
      Thread.Entry.new(
        kind: :ai_message,
        payload: %{"version" => 2, "role" => "user", "content" => "bad"},
        at: 2
      )

    malformed_session = Session.append(session, malformed)
    assert {:error, :invalid_context} = Projection.explain(malformed_session, %{})
    assert Projection.breakpoint(malformed_session) == nil
  end

  @tag obligation: ["jido.ai.conversation.I1", "jido.ai.conversation.I4"]
  test "builtin tool calls and simple tool outputs restore to ReqLLM values" do
    session = Session.new(id: "projection-tools", now: 1)
    builtin = ReqLLM.ToolCall.new_builtin("builtin-1", "web_search", Jason.encode!(%{query: "Jido"}))

    {:ok, session} =
      Projection.append(
        session,
        %ReqLLM.Message{role: :assistant, content: [], tool_calls: [builtin]},
        %{},
        2
      )

    {:ok, session} =
      Projection.append(
        session,
        %{role: :tool, name: "web_search", tool_call_id: "builtin-1", content: "found"},
        %{},
        3
      )

    assert Projection.breakpoint(session) == 1
    assert {:ok, %{context: context}} = Projection.context(session)
    [assistant, tool] = ReqLLM.Context.to_list(context)
    assert [call] = assistant.tool_calls
    assert ReqLLM.ToolCall.builtin?(call)
    assert tool.role == :tool
    assert tool.tool_call_id == "builtin-1"
  end
end
