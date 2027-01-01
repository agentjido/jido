defmodule Jido.AI.ModelExecution.ContextExplanationContractTest do
  use Covenant.Case, component: "jido.ai.model_execution", async: false

  import Mimic
  import Jido.Test.AI.ReActRuntime

  alias Jido.AI.Context.{Explanation, Snapshot}
  alias Jido.AI.Thread.Projection
  alias Jido.Plugin.{InferenceBudget, InferenceRecording}
  alias Jido.Test.AI.SimpleAgent

  @event [:jido, :ai, :model, :context_explanation]
  @moduletag obligation: ["jido.ai.model_execution.I2", "jido.ai.model_execution.I5", "jido.ai.model_execution.I7"]
  setup :set_mimic_global
  setup :verify_on_exit!

  setup do
    id = make_ref()
    :ok = :telemetry.attach(id, @event, &__MODULE__.receive_explanation/4, self())
    on_exit(fn -> :telemetry.detach(id) end)
    {:ok, observer: id}
  end

  def receive_explanation(@event, _, meta, owner), do: send(owner, {:explanation, meta})

  test "without a subscriber the standard attempt contains only the projection summary", %{observer: id} do
    :ok = :telemetry.detach(id)

    expect(ReqLLM, :generate_text, fn model, context, options ->
      refute Keyword.has_key?(options, :observer)
      {:ok, response(model, context, "Done", "answer")}
    end)

    agent = SimpleAgent.instantiate!(id: "no-observer")
    assert {:ok, %{status: :completed, model_attempts: [attempt]}, _} = run(agent, %{input: "Task"})
    snapshot = Snapshot.decode!(attempt.context.before)
    assert is_map(snapshot["metadata"]["projection"])
    refute Map.has_key?(snapshot["metadata"]["projection"], "decisions")
    refute Map.has_key?(attempt, :explanation)
    refute_received {:explanation, _}
  end

  test "a client without a bound callback did not receive the prepared request" do
    reject(&ReqLLM.generate_text/3)
    agent = SimpleAgent.instantiate!(id: "unavailable-binding")
    context = %{jido_ai_inference_binding: {"private-account", 1}}

    assert {:ok, %{status: :failed}, _} = run(agent, %{input: "Task", limits: %{retries: 0}}, context: context)
    assert_received {:explanation, %{explanation: report}}
    assert %{stage: :prepared, budget: nil, client_invoked: false, prepared: %{messages: count}} = report
    assert count > 0
    refute :erlang.term_to_binary(report) =~ "private-account"
  end

  test "retry and shared budget refusal identify the actual client calls" do
    owner = self()

    expect(ReqLLM, :generate_text, 1, fn _, context, _ ->
      send(owner, {:sent, context.messages})
      {:error, :timeout}
    end)

    agent = SimpleAgent.instantiate!(id: "explained")

    {{:ok, reply, _}, report} =
      InferenceBudget.with_run([model_calls: 1], fn context ->
        run(agent, %{input: "secret-task", limits: %{retries: 1}}, context: context)
      end)

    assert %{status: :blocked, model_calls: 1} = reply
    assert report.model_calls == 1
    assert_received {:sent, messages}
    refute_received {:sent, _}
    assert_received {:explanation, %{explanation: first} = meta}
    assert_received {:explanation, %{explanation: second}}
    refute_received {:explanation, _}
    assert %{version: 1, stage: :invoked, client_invoked: true, model_call: 1, model_attempt: 1} = first
    assert %{stage: :prepared, client_invoked: false, budget: :model_calls, model_call: 2, model_attempt: 2} = second
    refute first.model_attempt_id == second.model_attempt_id
    assert first.request_id == second.request_id
    assert first.run_id == second.run_id
    assert first.model_attempt_id == hd(reply.model_attempts).model_attempt_id
    assert first.prepared.messages == length(messages)
    assert first.prepared.bytes_by_role.user > 0
    assert first.thread_rev == 1
    assert byte_size(first.request_digest) == 64
    assert byte_size(second.request_digest) == 64
    assert [%{seq: 0, state: :included, change: :unchanged}] = first.entries
    refute :erlang.term_to_binary({meta, second}) =~ "secret-task"
    snapshot = Snapshot.decode!(hd(reply.model_attempts).context.before)
    refute Map.has_key?(snapshot["metadata"]["projection"], "decisions")
  end

  test "a local budget stop reports the projection without claiming preparation" do
    expect(ReqLLM, :generate_text, fn model, context, _ ->
      call = ReqLLM.ToolCall.new("secret-id", "add", ~s({"left":2,"right":3}))
      {:ok, tool_response(model, context, [call], "tool-request")}
    end)

    agent = SimpleAgent.instantiate!(id: "limit")

    assert {:ok, %{model_calls: 1, status: :blocked}, _} =
             run(agent, %{input: "secret-task", limits: %{model_calls: 1}})

    assert_received {:explanation, %{explanation: %{stage: :invoked}}}
    assert_received {:explanation, %{explanation: record}}

    assert %{stage: :projected, prepared: nil, request_digest: nil, budget: :model_calls, client_invoked: false} =
             record

    assert record.projected.messages == 4
    refute :erlang.term_to_binary(record) =~ "secret-"
  end

  test "the explanation retains projection reasons and never carries raw references" do
    session = Jido.Session.new(id: "session:secret-id", now: 1)

    session =
      Enum.reduce([:failed, :blocked], session, fn status, acc ->
        refs = %{run_id: "secret-#{status}"}
        acc = append!(acc, %{role: :user, content: "secret-#{status}"}, refs)
        Projection.observe(acc, :ai_request_outcome, %{status: status}, refs, 3)
      end)

    session = append!(session, %{role: :user, content: "secret-old"})

    session =
      append!(session, %{
        role: :assistant,
        content: "",
        tool_calls: [%{id: "secret-call", name: "lookup", arguments: %{id: "secret-input"}}]
      })

    agent = SimpleAgent.instantiate!(id: "recent", state: %{session: session})

    expect(ReqLLM, :generate_text, fn model, context, _ ->
      assert roles(context) == [:system, :user]
      {:ok, response(model, context, "secret-final", "final")}
    end)

    assert {:ok, %{status: :completed}, _} = run(agent, %{input: "secret-current", context: %{max_messages: 1}})
    assert_received {:explanation, %{explanation: record} = meta}

    assert Enum.map(record.entries, &{&1.seq, &1.reason}) == [
             {0, :request_not_completed},
             {2, :request_not_completed},
             {4, :outside_context_window},
             {5, :incomplete_tool_exchange},
             {6, :projected}
           ]

    assert record.truncated == false
    refute :erlang.term_to_binary(meta) =~ "secret-"
  end

  defmodule FileAgent do
    use Jido.AI.Agent, name: "context_files"

    ai do
      reasoning Jido.AI.Reasoning.ReAct
    end

    def jido_react_context(context, _) do
      # Each successful read replaces the previous one. Only a successful
      # write invalidates the latest read of this example's single file.
      {messages, _} =
        context.messages
        |> Enum.reverse()
        |> Enum.map_reduce(false, fn
          %{role: :tool, name: "edit", content: [%{text: "written"}]} = msg, _ ->
            {msg, true}

          %{role: :tool, name: "read", content: [part]} = msg, true ->
            {%{msg | content: [%{part | text: "older read"}]}, true}

          %{role: :tool, name: "read"} = msg, false ->
            {msg, true}

          msg, changed ->
            {msg, changed}
        end)

      %{context | messages: Enum.reverse(messages)}
    end
  end

  defmodule NoSources do
    use Jido.AI.Agent, name: "context_without_sources"

    ai do
      reasoning Jido.AI.Reasoning.ReAct
    end

    def jido_react_context(_context, _), do: ReqLLM.Context.new([ReqLLM.Context.user("secret-replacement")])
  end

  test "reports only the shortened read, retains the latest after denial and leaves both in the Thread" do
    old = String.duplicate("secret-old", 40)
    latest = String.duplicate("secret-latest", 30)

    for {module, edit, expected} <- [
          {SimpleAgent, "denied", [old, latest]},
          {FileAgent, "denied", ["older read", latest]},
          {FileAgent, "written", ["older read", "older read"]}
        ] do
      session =
        Jido.Session.new()
        |> append!(%{role: :user, content: "secret-first"})
        |> exchange("secret-1", "read", old)
        |> exchange("secret-2", "read", latest)
        |> exchange("secret-edit", "edit", edit)
        |> append!(%{role: :assistant, content: "secret-reply"})

      expect(ReqLLM, :generate_text, fn model, context, _ ->
        assert for(%{role: :tool, name: "read"} = m <- context.messages, do: message_text(m)) == expected
        {:ok, response(model, context, "done", "answer")}
      end)

      agent = module.instantiate!(id: "files", state: %{session: session})
      assert {:ok, %{status: :completed}, next} = run_as(module, agent, %{input: "secret-next"})
      assert_received {:explanation, %{explanation: record}}
      assert record.details == :complete
      refute JSON.encode!(record) =~ "secret-"
      assert {:ok, %{messages: history}} = Projection.project(next.state.session, %{})
      assert for(%{role: :tool, name: "read", content: bytes} <- history, do: bytes) == [old, latest]
      changed = for %{change: :shortened, role: :tool} = e <- record.entries, do: e
      assert Enum.all?(changed, &(&1.before_bytes > &1.after_bytes))

      if module == SimpleAgent do
        assert changed == []
        assert [%{name: "model-request"}] = record.operations
      else
        assert Enum.map(changed, & &1.seq) == if(edit == "denied", do: [2], else: [2, 4])
        assert [%{name: "react-context", changed: true}, %{name: "model-request"}] = record.operations
        assert record.prepared.bytes_by_role.tool < record.projected.bytes_by_role.tool
      end
    end
  end

  test "a transform that drops message provenance leaves change details unavailable" do
    expect(ReqLLM, :generate_text, fn model, context, _ ->
      assert message_text(hd(context.messages)) == "secret-replacement"
      {:ok, response(model, context, "done", "answer")}
    end)

    agent = NoSources.instantiate!(id: "no-sources")
    assert {:ok, %{status: :completed}, _} = run_as(NoSources, agent, %{input: "secret-before"})
    assert_received {:explanation, %{explanation: record}}
    assert record.details == :partial
    assert [%{change: :unavailable}] = record.entries
    refute JSON.encode!(record) =~ "secret-"
  end

  test "custom and old operation IDs do not displace the current transforms" do
    observer = Explanation.start(%{model_calls: 1, react_context: FileAgent}, %{}, "attempt")
    decision = %{seq: 1, entry_id: "private-id", state: :future, reason: :custom}
    projection = %{metadata: %{projection: %{decisions: [decision]}}, request: %{context: %{messages: []}}}
    change = %{before_digest: "a", after_digest: "b"}
    unchanged = %{before_digest: "a", after_digest: "a"}

    operations = %{
      "react-context:secret:2" => unchanged,
      "react-context:#{inspect(FileAgent)}:1" => unchanged,
      "react-context:#{inspect(FileAgent)}:2" => change,
      "model-request:custom" => change,
      "model-request:2" => unchanged
    }

    prepared = Map.merge(projection, %{operations: operations, digest: "request"})
    Explanation.observe(observer, projection, prepared, fn -> {{:ok, :recorded}, nil} end)
    assert_received {:explanation, %{explanation: report}}
    assert [%{name: "react-context", changed: true}, %{name: "model-request", changed: false}] = report.operations
    assert [%{state: :unknown, change: :unavailable}] = report.entries
    assert report.details == :partial
    refute JSON.encode!(report) =~ "secret"
  end

  test "a large Thread has a bounded, explicitly truncated report" do
    session =
      Enum.reduce(1..128, Jido.Session.new(), fn i, acc ->
        append!(acc, %{role: :user, content: "secret-#{i}"})
      end)

    expect(ReqLLM, :generate_text, fn model, context, _ ->
      {:ok, response(model, context, "done", "answer")}
    end)

    agent = SimpleAgent.instantiate!(id: "large", state: %{session: session})
    assert {:ok, %{status: :completed}, _} = run(agent, %{input: "secret-next", context: %{max_messages: 2}})
    assert_received {:explanation, %{explanation: record}}
    assert record.truncated
    assert record.entry_count == 129
    assert length(record.entries) < record.entry_count
    assert List.last(record.entries).seq == 128
    assert :erlang.external_size(record) <= Explanation.max_bytes()
    assert byte_size(JSON.encode!(record)) <= Explanation.max_bytes()
    refute JSON.encode!(record) =~ "secret-"
  end

  test "recording and replay report different stages for the same response" do
    expect(ReqLLM, :generate_text, fn model, context, _ ->
      {:ok, response(model, context, "done", "answer")}
    end)

    agent = SimpleAgent.instantiate!(id: "replay")

    run = fn session ->
      context = InferenceRecording.bind(%{}, session, "task")
      run(agent, %{input: "secret-replay"}, context: context)
    end

    assert {:ok, {:ok, %{status: :completed}, _}, tape} = InferenceRecording.record(run)
    assert {:ok, {:ok, %{status: :completed}, _}} = InferenceRecording.replay(tape, run)
    assert_received {:explanation, %{explanation: %{stage: :invoked, client_invoked: true}}}
    assert_received {:explanation, %{explanation: %{stage: :replayed, client_invoked: false}}}
  end

  test "a streaming client failure is still an invocation" do
    expect(ReqLLM, :stream_text, fn _, _, _ -> {:error, :closed} end)
    agent = SimpleAgent.instantiate!(id: "stream")
    assert {:ok, %{status: :failed}, _} = run(agent, %{input: "connect", stream: true, limits: %{retries: 0}})
    assert_received {:explanation, %{explanation: %{stage: :invoked, client_invoked: true}}}
  end

  @tag :tmp_dir
  test "the explanation and settled Turn share the same correlation IDs", c do
    id = make_ref()
    :ok = :telemetry.attach(id, [:jido, :agent_server, :turn, :settled], &__MODULE__.receive_turn/4, self())
    on_exit(fn -> :telemetry.detach(id) end)
    {_, server, _, _} = start_persisted_agent(c.tmp_dir, "explanation")

    expect(ReqLLM, :generate_text, fn model, context, _ ->
      {:ok, response(model, context, "done", "answer")}
    end)

    signal = SimpleAgent.request_signal!(%{input: "secret-current"})
    assert {:ok, %{status: :committed}} = Jido.AgentServer.call(server, signal, 10_000)
    assert_receive {:explanation, meta}
    assert_receive {:settled, turn}, 2000

    for key <- [:turn_id, :agent_id, :trace_id, :span_id] do
      assert is_binary(meta[key]), inspect({key, Map.drop(meta, [:explanation])})
      assert meta[key] == turn[key]
    end

    assert meta.explanation.request_id == signal.id
    assert Explanation.event() == @event
  end

  def receive_turn(_, _, meta, owner), do: send(owner, {:settled, meta})

  defp exchange(session, id, name, content) do
    call = %{id: id, name: name, arguments: %{path: "secret-path"}}

    session
    |> append!(%{role: :assistant, content: "", tool_calls: [call]})
    |> append!(%{role: :tool, content: content, name: name, tool_call_id: id})
  end

  defp append!(session, msg, refs \\ %{private: "secret-refs"}) do
    {:ok, session} = Projection.append(session, msg, refs, 2)
    session
  end
end
