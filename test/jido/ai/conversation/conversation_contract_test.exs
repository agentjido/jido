defmodule Jido.AI.Conversation.ContractTest do
  use Covenant.Case, component: "jido.ai.conversation", async: true

  alias Jido.AI.Reasoning.ReAct.Actions.{ExecuteTool, RecordToolResults}
  alias Jido.AI.Thread.Projection
  alias Jido.{Session, Thread}

  defmodule AttachmentTool do
    use Jido.Action,
      name: "conversation_contract_attachment_tool",
      schema: Jido.Joi.object(%{}),
      output_schema: ReqLLM.ToolResult.schema()

    def result do
      %ReqLLM.ToolResult{
        content: [
          ReqLLM.Message.ContentPart.text("Chart ready"),
          ReqLLM.Message.ContentPart.image_url("https://example.com/chart.png"),
          ReqLLM.Message.ContentPart.image(<<255, 0, 16>>, "image/png"),
          ReqLLM.Message.ContentPart.file(<<0, 7, 251>>, "report.pdf", "application/pdf", %{"source" => "tool"})
        ],
        output: %{asset_id: "asset-1"},
        metadata: %{source: "contract"}
      }
    end

    @impl true
    def run(_params, _context), do: {:ok, Jido.Action.Output.preserve(result())}
  end

  @window %{session_id: "conversation", max_messages: 4, max_bytes: 200_000, max_session_bytes: 524_288}

  @tag obligation: "jido.ai.conversation.I5"
  test "admission reads a bounded prefix and preserves identity across local sequence changes" do
    [first, second, third] = batches = Enum.map(1..3, &reply_batch/1)
    stream = Stream.concat([third, second], Stream.map([first], fn _ -> flunk("unbounded read") end))
    assert {:ok, session} = Projection.window(stream, @window)
    assert {:ok, %{entries: actual}} = Projection.explain(session, @window)
    full = Session.append(Session.new(), List.flatten(batches))
    assert {:ok, %{entries: expected}} = Projection.explain(full, @window)
    identity = &Map.drop(&1, [:seq])
    assert Enum.map(actual, identity) == Enum.map(expected, identity)
    assert Enum.count(session.thread.entries) == 6
    assert Enum.count(session.thread.entries, &(&1.kind == :ai_request_outcome)) == 2
    assert {:ok, empty} = Projection.window([], @window)
    assert empty.thread.entries == []
    encoded = Enum.map(third, &Thread.Entry.encode/1)
    assert {:ok, single} = Projection.window([encoded, second], %{@window | max_bytes: 1})
    assert Enum.map(single.thread.entries, & &1.id) == Enum.map(third, & &1.id)
  end

  @tag obligation: "jido.ai.conversation.I5"
  test "invalid history or an insufficient Session budget stops admission" do
    [user, answer, outcome] = batch = reply_batch(1)
    assert {:error, :invalid_window} = Projection.window([], %{@window | max_messages: 0})
    assert {:error, :unavailable} = Projection.window([{:error, :unavailable}], @window)
    assert {:error, {:session_too_large, n, 1}} = Projection.window([batch], %{@window | max_session_bytes: 1})
    assert n > 1
    assert {:error, :invalid_context} = Projection.window([batch, batch], @window)

    for invalid <- [
          [],
          [user, answer],
          [user, user, outcome],
          [user, %{}, outcome],
          [user, answer, %{outcome | payload: %{"status" => "failed"}}],
          [user, answer, %{outcome | refs: %{run_id: "another"}}]
        ] do
      assert {:error, :invalid_context} = Projection.window([invalid], @window)
    end
  end

  @tag obligation: ["jido.ai.conversation.I1", "jido.ai.conversation.I5"]
  test "a parallel tool exchange cannot cross a reply boundary" do
    refs = %{run_id: "parallel"}
    calls = for id <- ["one", "two"], do: %{name: "lookup", id: id, arguments: %{}}

    session =
      Session.new()
      |> append!(%{role: :user, content: "lookup"}, 1, refs)
      |> append!(%{role: :assistant, content: "", tool_calls: calls}, 2, refs)
      |> append!(%{role: :tool, content: "2", name: "lookup", tool_call_id: "two"}, 3, refs)
      |> append!(%{role: :tool, content: "1", name: "lookup", tool_call_id: "one"}, 4, refs)
      |> append!(%{role: :assistant, content: "done"}, 5, refs)
      |> Projection.observe(:ai_request_outcome, %{status: :completed}, refs, 6)

    batch = session.thread.entries
    assert {:ok, kept} = Projection.window([batch], @window)
    assert kept.thread.entries == batch
    assert {:error, :invalid_context} = Projection.window([List.delete_at(batch, 2)], @window)
  end

  defp reply_batch(number) do
    refs = %{run_id: "run-#{number}"}

    session =
      Session.new()
      |> append!(%{role: :user, content: "q#{number}"}, 1, refs)
      |> append!(%{role: :assistant, content: "a#{number}"}, 2, refs)
      |> Projection.observe(:ai_request_outcome, %{status: :completed}, refs, 3)

    session.thread.entries
  end

  @tag obligation: ["jido.ai.conversation.I1", "jido.ai.conversation.I2"]
  test "projection reports the exact reason for each message decision" do
    session = Session.new(id: "contract-decisions", now: 1)
    session = append!(session, %{role: :user, content: "Failed"}, 2, %{run_id: "failed"})

    session =
      Projection.observe(
        session,
        :ai_request_outcome,
        %{status: :failed},
        %{run_id: "failed"},
        3
      )

    session = append!(session, %{role: :user, content: "Old"}, 4)

    session =
      append!(
        session,
        %{
          role: :assistant,
          content: "",
          tool_calls: [%{id: "open", name: "lookup", arguments: %{id: 1}}]
        },
        5
      )

    session = append!(session, %{role: :user, content: "Current"}, 6)

    assert {:ok, explanation} = Projection.explain(session, %{max_messages: 1})
    [failed, old, open, current] = explanation.decisions

    assert Map.drop(failed, [:entry_id]) == %{
             seq: 0,
             state: :excluded,
             reason: :request_not_completed,
             refs: %{run_id: "failed"}
           }

    assert Map.drop(old, [:entry_id]) == %{
             seq: 2,
             state: :excluded,
             reason: :outside_context_window,
             refs: %{}
           }

    assert Map.drop(open, [:entry_id]) == %{
             seq: 3,
             state: :excluded,
             reason: :incomplete_tool_exchange,
             refs: %{}
           }

    assert Map.drop(current, [:entry_id]) == %{
             seq: 4,
             state: :included,
             reason: :projected,
             refs: %{}
           }

    assert explanation.available_messages == 2
    assert explanation.included_messages == 1
    assert explanation.dropped_messages == 1
    assert explanation.first_seq == 4
    assert explanation.last_seq == 4
    assert Enum.map(explanation.messages, &{&1.role, &1.content}) == [{:user, "Current"}]

    assert {:ok, projection} = Projection.project(session, %{max_messages: 1})
    refute Map.has_key?(projection, :entries)
    refute Map.has_key?(projection, :decisions)
    assert projection.included_messages == 1

    assert {:ok, messages} = Projection.messages(session)

    assert Enum.map(messages, &{&1.role, &1.content}) == [
             {:user, "Old"},
             {:user, "Current"}
           ]
  end

  @tag obligation: "jido.ai.conversation.I3"
  test "projection distinguishes stored entries with the same ID by sequence" do
    empty = Session.new(id: "repeated-entry-id", now: 1)

    [old, new] =
      empty
      |> append!(%{role: :user, content: "Old"}, 9)
      |> append!(%{role: :user, content: "New"}, 3)
      |> then(&Thread.to_list(&1.thread))

    session = Session.append(empty, [old, %{new | id: old.id}])
    assert {:ok, ^session} = session |> Session.encode() |> Session.decode()
    assert {:ok, result} = Projection.explain(session, %{max_messages: 1})
    assert [%{id: id, seq: 1}] = result.entries
    assert id == old.id
    assert [%{role: :user, content: "New"}] = result.messages

    assert [
             %{entry_id: ^id, seq: 0, state: :excluded, reason: :outside_context_window},
             %{entry_id: ^id, seq: 1, state: :included, reason: :projected}
           ] = result.decisions
  end

  @tag obligation: ["jido.ai.conversation.I1", "jido.ai.conversation.I4"]
  test "projection restores rich content, reasoning, and thread source metadata" do
    session = Session.new(id: "contract-rich-context", now: 1)
    image = ReqLLM.Message.ContentPart.image(<<0, 127, 255>>, "image/png", %{"quality" => "high"})
    file = ReqLLM.Message.ContentPart.file(<<252, 8, 0>>, "input.pdf", "application/pdf")

    user =
      ReqLLM.Context.user([
        ReqLLM.Message.ContentPart.text("Inspect this image."),
        ReqLLM.Message.ContentPart.image_url("https://example.com/image.png"),
        image,
        file
      ])

    assistant = %ReqLLM.Message{
      ReqLLM.Context.assistant("Done")
      | reasoning_details: [
          %ReqLLM.Message.ReasoningDetails{
            text: "Short reasoning",
            signature: "opaque",
            provider: :openai,
            format: "contract",
            index: 0
          }
        ]
    }

    session = append_req!(session, user, 2, %{run_id: "rich"})
    session = append_req!(session, assistant, 3, %{run_id: "rich"})
    session = session |> Session.encode() |> Session.decode!()

    assert {:ok, projection} = Projection.context(session)
    [restored_user, restored_assistant] = ReqLLM.Context.to_list(projection.context)

    assert [text, url, ^image, ^file] = restored_user.content

    assert Enum.map([text, url], &{&1.type, &1.text, &1.url}) == [
             {:text, "Inspect this image.", nil},
             {:image_url, nil, "https://example.com/image.png"}
           ]

    assert restored_assistant.reasoning_details == assistant.reasoning_details

    assert restored_user.metadata.jido.source == %{
             type: :thread_entry,
             entry_id: Enum.at(session.thread.entries, 0).id,
             seq: 0,
             at: 2,
             refs: %{run_id: "rich"}
           }

    assert restored_assistant.metadata.jido.source.seq == 1
  end

  @tag obligation: ["jido.ai.conversation.I1", "jido.ai.conversation.I4"]
  test "a saved tool exchange restores typed reasoning details for the next provider request" do
    for provider <- [:openai, :openai_codex] do
      call = ReqLLM.ToolCall.new("read-1", "read", "{}")

      detail = %ReqLLM.Message.ReasoningDetails{
        provider: provider,
        index: 2,
        text: "Read the file",
        signature: "opaque",
        encrypted?: true,
        format: "responses",
        provider_data: %{"id" => "rs_2", "summary" => []}
      }

      assistant = %{ReqLLM.Context.assistant("", tool_calls: [call]) | reasoning_details: [detail]}
      result = ReqLLM.Context.tool_result("read-1", "read", %{ok: true})

      session =
        Session.new()
        |> append!(assistant, 2)
        |> append!(result, 3)
        |> Session.encode()
        |> JSON.encode!()
        |> JSON.decode!()
        |> Session.decode!()

      assert [%{"index" => 2, "provider" => name}] = hd(session.thread.entries).payload["reasoning_details"]
      assert name == Atom.to_string(provider)
      assert {:ok, %{context: %{messages: [restored, tool]}}} = Projection.context(session)
      assert restored.reasoning_details == [detail]
      assert [%{id: "read-1"}] = restored.tool_calls
      assert tool.tool_call_id == "read-1"
    end
  end

  @tag obligation: "jido.ai.conversation.I4"
  test "invalid portable reasoning fails projection without creating provider atoms" do
    unknown = "unknown_provider_#{System.unique_integer([:positive])}"

    for bad <- [%{"provider" => unknown}, %{"index" => "wrong"}, 42] do
      message = %{role: :assistant, content: "answer", reasoning_details: [bad]}
      assert {:error, :invalid_context} = Projection.context(append!(Session.new(), message, 1))
    end

    assert_raise ArgumentError, fn -> String.to_existing_atom(unknown) end
  end

  @tag obligation: ["jido.ai.conversation.I1", "jido.ai.conversation.I4"]
  test "projection completes multi-call exchanges and preserves tool-call metadata" do
    session = Session.new(id: "contract-tool-exchange", now: 1)

    first =
      "call-1"
      |> ReqLLM.ToolCall.new("lookup", Jason.encode!(%{id: "42"}))
      |> ReqLLM.ToolCall.put_metadata(%{provider_native: :openai, trace_id: "trace-1"})

    second = ReqLLM.ToolCall.new("call-2", "search", Jason.encode!(%{query: "jido"}))
    assistant = ReqLLM.Context.assistant("", tool_calls: [first, second])

    session = append_req!(session, assistant, 2)
    session = append_req!(session, ReqLLM.Context.tool_result("call-1", "lookup", %{ok: true}), 3)

    assert {:ok, %{messages: []}} = Projection.project(session, %{})
    assert Projection.breakpoint(session) == nil

    session =
      append_req!(session, ReqLLM.Context.tool_result("call-2", "search", %{found: 1}), 4)

    assert Projection.breakpoint(session) == 2
    assert {:ok, projection} = Projection.context(session)
    [restored_assistant, first_result, second_result] = ReqLLM.Context.to_list(projection.context)
    [restored_first, restored_second] = restored_assistant.tool_calls

    assert ReqLLM.ToolCall.to_map(restored_first) == %{
             id: "call-1",
             name: "lookup",
             arguments: %{"id" => "42"},
             metadata: %{
               "provider_native" => "openai",
               "trace_id" => "trace-1"
             }
           }

    assert ReqLLM.ToolCall.metadata(restored_first) == %{
             "provider_native" => "openai",
             "trace_id" => "trace-1"
           }

    assert ReqLLM.ToolCall.to_map(restored_second) == %{
             id: "call-2",
             name: "search",
             arguments: %{"query" => "jido"}
           }

    assert first_result.tool_call_id == "call-1"
    assert second_result.tool_call_id == "call-2"
  end

  @tag obligation: ["jido.ai.conversation.I1", "jido.ai.conversation.I3"]
  test "a small window keeps the latest complete exchange in a long Thread" do
    history_size = 1_024

    history =
      for index <- 1..history_size do
        %{
          at: index + 1,
          kind: :ai_message,
          payload: %{"version" => 1, "role" => "user", "content" => "Earlier question #{index}"}
        }
      end

    session = Session.new(id: "contract-long-window", now: 1) |> Session.append(history)

    call = ReqLLM.ToolCall.new("lookup-1", "lookup", ~s({"id":42}))
    latest = history_size + 2
    session = append!(session, %{role: :user, content: "Current question"}, latest)
    session = append_req!(session, ReqLLM.Context.assistant("", tool_calls: [call]), latest + 1)
    session = append_req!(session, ReqLLM.Context.tool_result("lookup-1", "wrong_name", %{}), latest + 2)
    session = append_req!(session, ReqLLM.Context.tool_result("lookup-1", "lookup", %{ok: true}), latest + 3)
    session = append_req!(session, ReqLLM.Context.assistant("Complete"), latest + 4)

    assert {:ok, projection} = Projection.explain(session, %{max_messages: 1, max_bytes: 1})
    assert Enum.map(projection.messages, & &1.role) == [:user, :assistant, :tool, :assistant]
    assert projection.available_messages == history_size + 4
    assert projection.included_messages == 4
    assert projection.dropped_messages == history_size
    assert projection.first_seq == history_size
    assert projection.last_seq == history_size + 4
    assert Projection.breakpoint(session) == projection.last_seq

    {older, current} = Enum.split(projection.decisions, history_size)
    assert Enum.map(older, & &1.seq) == Enum.to_list(0..(history_size - 1))
    assert Enum.all?(older, &(&1.reason == :outside_context_window))

    assert Enum.map(current, & &1.reason) ==
             [:projected, :projected, :incomplete_tool_exchange, :projected, :projected]
  end

  @tag obligation: ["jido.ai.conversation.I1", "jido.ai.conversation.I3"]
  test "projection keeps a complete latest turn when a limit is smaller than that turn" do
    session = Session.new(id: "contract-window", now: 1)
    session = append!(session, %{role: :user, content: "Old question"}, 2)
    session = append!(session, %{role: :assistant, content: "Old answer"}, 3)
    session = append!(session, %{role: :user, content: "New question"}, 4)
    session = append!(session, %{role: :assistant, content: "New answer"}, 5)

    assert {:ok, projection} = Projection.project(session, %{max_messages: 1})

    assert Enum.map(projection.messages, &{&1.role, &1.content}) == [
             {:user, "New question"},
             {:assistant, "New answer"}
           ]

    assert projection.available_messages == 4
    assert projection.included_messages == 2
    assert projection.dropped_messages == 2
    assert projection.first_seq == 2
    assert projection.last_seq == 3

    assert {:ok, unlimited} = Projection.project(session, %{max_messages: 0, max_bytes: -1})
    assert unlimited.included_messages == 4
  end

  @tag obligation: [
         "jido.ai.conversation.I1",
         "jido.ai.conversation.I2",
         "jido.ai.conversation.I3"
       ]
  test "projection keeps recent complete exchanges and excludes observations" do
    session = Session.new(id: "contract-projection", now: 1)

    session = append!(session, %{role: :user, content: "Old question"}, 2)
    session = append!(session, %{role: :assistant, content: "Old answer"}, 3)

    session =
      Projection.observe(
        session,
        :ai_model_attempt,
        %{version: 1, status: :ok},
        %{request_id: "request-1"},
        4
      )

    session = append!(session, %{role: :user, content: "Incomplete"}, 5)

    session =
      append!(
        session,
        %{
          role: :assistant,
          content: "",
          tool_calls: [%{id: "open", name: "lookup", arguments: %{}}]
        },
        6
      )

    session = append!(session, %{role: :user, content: "Current question"}, 7)
    session = append!(session, %{role: :assistant, content: "Current answer"}, 8)

    assert {:ok, projection} =
             Projection.project(session, %{max_messages: 2, max_bytes: 10_000})

    assert Enum.map(projection.messages, &{&1.role, text(&1)}) == [
             {:user, "Current question"},
             {:assistant, "Current answer"}
           ]

    assert [_attempt] = Thread.filter_by_kind(session.thread, :ai_model_attempt)
  end

  @tag obligation: "jido.ai.conversation.I4"
  test "file references take precedence over inline data in saved messages" do
    session = Session.new(id: "contract-file-reference", now: 1)

    message = %{
      role: :user,
      content: [
        %{type: :file, file_id: "file-direct", data: "dGVzdA=="},
        %{type: :file, source: %{file_id: "file-nested"}, data: "dGVzdA=="}
      ]
    }

    session = session |> append!(message, 2) |> Session.encode() |> Session.decode!()
    assert {:ok, %{context: context}} = Projection.context(session)
    assert [restored] = ReqLLM.Context.to_list(context)

    assert [
             %{type: :file, file_id: "file-direct", data: nil},
             %{type: :file, file_id: "file-nested", data: nil}
           ] = restored.content
  end

  @tag obligation: "jido.ai.conversation.I4"
  test "ReAct tool content parts and metadata survive execution and context restoration" do
    session = Session.new(id: "contract-content-parts", now: 1)
    assert %{content: [_, _, image, file]} = AttachmentTool.result()

    call = %{
      id: "image-1",
      name: "image_result",
      arguments: %{},
      params: %{},
      executor: %{kind: :action, target: AttachmentTool},
      tool: %{kind: :action, name: "image_result"}
    }

    session =
      append!(
        session,
        %{
          role: :assistant,
          content: "",
          tool_calls: [Map.take(call, [:id, :name, :arguments])]
        },
        2
      )

    turn = %{
      session: Session.encode(session),
      request_id: "request-1",
      run_id: "run-1",
      max_tool_output_bytes: 4_096,
      model_attempt: 1,
      tool_rounds: 0,
      tool_call_count: 0,
      tool_error_count: 0,
      tool_attempts: [],
      model_outcome: %{kind: :tool_calls}
    }

    assert {:ok, %{outcome: %{status: :ok}} = execution} = ExecuteTool.run(%{call: call}, %{})
    results = [%{id: call.id, name: call.name, outcome: %{status: :ok, value: execution}}]
    assert {:ok, %{turn: %{tool_error_count: 0} = turn}} = RecordToolResults.run(%{turn: turn, results: results}, %{})

    session = Session.decode!(turn.session)
    assert {:ok, %{context: context}} = Projection.context(session)
    [_assistant, tool] = ReqLLM.Context.to_list(context)
    assert [%{type: :text}, %{type: :image_url}, ^image, ^file] = tool.content
    assert tool.metadata.tool_output == %{"asset_id" => "asset-1"}
    assert tool.metadata["source"] == "contract"
  end

  defp append!(session, message, at, refs \\ %{}) do
    {:ok, session} = Projection.append(session, message, refs, at)
    session
  end

  defp append_req!(session, message, at, refs \\ %{}), do: append!(session, message, at, refs)

  defp text(message) do
    case message.content do
      content when is_binary(content) -> content
      content -> content |> Enum.filter(&(&1.type == :text)) |> Enum.map_join(& &1.text)
    end
  end
end
