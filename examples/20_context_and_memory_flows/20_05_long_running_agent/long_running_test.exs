Code.require_file("transcript.ex", __DIR__)
Code.require_file("recall_turn.ex", __DIR__)
Code.require_file("long_running.ex", __DIR__)
Code.require_file("support/offline_client.ex", __DIR__)
Code.require_file("offline_conversation.ex", __DIR__)

defmodule Jido.Examples.ContextMemory.LongRunningTest do
  use ExUnit.Case, async: true

  @moduletag :integration
  @moduletag :example
  @moduletag :tmp_dir

  alias Jido.{AgentServer, Session, Thread}
  alias Jido.AI.Thread.Projection
  alias Jido.Examples.ContextMemory.LongRunning
  alias Jido.Examples.ContextMemory.LongRunning.{Agent, OfflineClient, OfflineConversation, RecallTurn, Transcript}

  defmodule EmptySummary do
    def generate_text(model, context, _options),
      do: {:ok, %ReqLLM.Response{id: "empty-summary", model: model, context: context}}
  end

  defmodule CacheUsageClient do
    @behaviour Jido.AI.InferenceClient

    for {name, arity} <- Jido.AI.InferenceClient.behaviour_info(:callbacks), name != :generate_text do
      @impl true
      defdelegate unquote(name)(unquote_splicing(Macro.generate_arguments(arity, __MODULE__))), to: OfflineClient
    end

    @impl true
    def generate_text(model, context, options) do
      {:ok, answer} = OfflineClient.generate_text(model, context, options)
      usage = %{input_tokens: 1_344, output_tokens: 8, cache_read_tokens: 1_024, cache_write_tokens: 128}
      {:ok, %{answer | usage: usage}}
    end
  end

  test "provider options reach inference and a reported cache read survives archival", %{tmp_dir: path} do
    with_app(path, fn app, _database ->
      app =
        Map.merge(app, %{
          inference: CacheUsageClient,
          model: "anthropic:claude-haiku-4-5",
          prompt_cache: %{enabled: true, ttl: "5m"},
          options: %{provider_options: %{anthropic_cache_messages: -1}}
        })

      assert {:ok, %{status: :completed}} = LongRunning.ask(app, "Cache exercise")
      assert {:ok, saved} = Transcript.read(app.table, 1)

      assert [%{requested: true, requested_ttl: "5m", read_tokens: 1_024, write_tokens: 128}] =
               LongRunning.cache_report(saved)

      assert [
               %{
                 "anthropic_cache_messages" => -1,
                 "anthropic_prompt_cache" => true,
                 "anthropic_prompt_cache_ttl" => "5m"
               }
             ] = provider_options(saved)
    end)
  end

  test "trimming and model compaction leave the complete archive available to ReAct", %{tmp_dir: path} do
    with_app(path, fn app, database ->
      for number <- 1..6 do
        assert {:ok, %{number: ^number, status: :completed}} = LongRunning.ask(app, "Observation #{number}")
      end

      assert :ok = LongRunning.compact(app)
      assert %{through: 0, text: nil} = Transcript.summary(app.table)
      assert {:ok, original} = Transcript.read(app.table, 1)
      assert [:ai_message, :ai_model_attempt, :ai_message, :ai_request_outcome] = kinds(original)

      assert {:ok, window} = LongRunning.window(app)
      assert {:ok, messages} = Projection.messages(window)
      assert user_messages(messages) == ["Observation 3", "Observation 4", "Observation 5", "Observation 6"]

      failing = %{app | compaction: {:model, "offline:archive-summary", EmptySummary}}
      assert {:error, :invalid_compaction_summary} = LongRunning.compact(failing)
      assert %{through: 0, text: nil} = Transcript.summary(app.table)

      model = %{app | compaction: {:model, "offline:archive-summary", OfflineClient}}
      assert :ok = LongRunning.compact(model)
      assert %{through: 2, text: "Reviewed archived history through Turn 2."} = Transcript.summary(app.table)
      assert :ok = LongRunning.compact(model)

      assert :ok = Transcript.close(app.table)
      assert {:ok, _table} = Transcript.open(app.table, database, app.address)
      assert {:ok, ^original} = Transcript.read(app.table, 1)
      assert {:ok, deterministic} = LongRunning.window(app)
      assert {:ok, deterministic_messages} = Projection.messages(deterministic)
      assert deterministic_messages == messages

      assert {:ok, with_summary} = LongRunning.window(model)
      assert {:ok, messages} = Projection.messages(with_summary)
      assert [summary, "Observation 3" | _rest] = user_messages(messages)
      assert summary =~ "Archive summary through Turn 2"
      refute "Observation 1" in user_messages(messages)

      assert {:ok, recalled} = LongRunning.ask(model, "Recall turn 1")
      assert :ai_tool_attempt in kinds(recalled)
      assert archived_tool_output(recalled)["turn"] == 1
      assert archived_tool_output(recalled)["excerpt"] =~ "Observation 1"

      assert {:ok, missing} = LongRunning.ask(model, "Recall turn 900")
      assert archived_tool_output(missing) == %{"turn" => 900, "status" => "not_found"}
      assert {:ok, server} = Jido.resolve_agent(app.instance, app.address)
      assert %{agent_revision: 8, agent: %{state: %{session: nil}}} = AgentServer.snapshot(server)
    end)
  end

  test "manual compaction keeps an approved decision and exact recall across restart", %{tmp_dir: path} do
    directory = Path.join(path, "manual")
    config = %{compaction: :manual, prompt_cache: %{enabled: true}, model: "openai:gpt-4o-mini"}

    original =
      OfflineConversation.with_app(directory, :new, fn base ->
        app = Map.merge(base, config)
        assert {:ok, first} = LongRunning.ask(app, "Decision A. Draft version 17.")
        assert {:ok, _} = LongRunning.ask(app, "Next")
        assert {:ok, _} = LongRunning.ask(app, "Latest")

        assert :ok =
                 LongRunning.compact(app, 1, fn %{through: 0}, [%{turn: 1, messages: [user, _]}] ->
                   assert user["content"] == "Decision A. Draft version 17."
                   {:ok, "Decision A."}
                 end)

        assert {:ok, session} = LongRunning.window(app)
        assert {:ok, messages} = Projection.messages(session)
        assert [summary, "Next", "Latest"] = user_messages(messages)
        assert summary =~ "Decision A."
        refute summary =~ "Draft"
        first
      end)

    refute Process.whereis(OfflineConversation)

    OfflineConversation.with_app(directory, :resume, fn base ->
      app = Map.merge(base, config)
      assert {:ok, ^original} = Transcript.read(app.table, 1)
      assert %{through: 1, text: "Decision A."} = Transcript.summary(app.table)
      assert {:ok, before} = LongRunning.window(app)
      assert {:ok, [%{role: :user, content: note} | _]} = Projection.messages(before)
      assert :ok = LongRunning.compact(app, 2, fn prior, [%{turn: 2}] -> {:ok, prior.text} end)
      assert %{through: 2} = Transcript.summary(app.table)
      assert {:ok, updated} = LongRunning.window(app)
      assert {:ok, [%{role: :user, content: ^note} | _]} = Projection.messages(updated)
      assert {:ok, record} = LongRunning.ask(app, "Recall turn 1")
      assert archived_tool_output(record)["excerpt"] =~ "Draft version 17."
      assert [before_tool, after_tool] = LongRunning.cache_report(record)

      for report <- [before_tool, after_tool] do
        assert %{requested: true, read_tokens: 0, write_tokens: 0} = report
      end

      key = app.address.id
      assert [%{"prompt_cache_key" => ^key}] = provider_options(original)
      assert [%{"prompt_cache_key" => ^key}, %{"prompt_cache_key" => ^key}] = provider_options(record)
    end)

    refute Process.whereis(OfflineConversation)
    assert :undefined == :dets.info(Transcript)
  end

  test "rejects an invalid or stale summary and never compacts a pending request", %{tmp_dir: path} do
    with_app(path, fn base, _database ->
      app = %{base | compaction: :manual}
      for n <- 1..5, do: assert({:ok, _} = LongRunning.ask(app, "Message #{n}"))
      rejected = fn _, _ -> flunk("invalid ranges must not call the reducer") end
      for last <- [0, 5, 6], do: assert({:error, :invalid_compaction_range} = LongRunning.compact(app, last, rejected))
      old = Transcript.summary(app.table)

      for invalid <- [" ", String.duplicate("a", 769), <<255>>, :bad] do
        assert {:error, :invalid_compaction_summary} = LongRunning.compact(app, 1, fn _, _ -> {:ok, invalid} end)
      end

      assert {:error, :needs_review} = LongRunning.compact(app, 1, fn _, _ -> {:error, :needs_review} end)
      small = Map.put(app, :window, %{max_turns: 1, max_bytes: 2000, max_messages: 8, max_session_bytes: 10})
      assert {:error, {:session_too_large, _, 10}} = LongRunning.compact(small, 1, fn _, _ -> {:ok, "Note"} end)
      assert ^old = Transcript.summary(app.table)

      assert {:error, :stale_revision} =
               LongRunning.compact(app, 2, fn _, _ ->
                 :ok = LongRunning.compact(app, 1, fn _, _ -> {:ok, "Approved"} end)
                 {:ok, "Stale"}
               end)

      assert {:error, :invalid_compaction_range} = LongRunning.compact(app, 1, rejected)
      assert {:error, :stale_revision} = Transcript.reserve(app.table, %{number: 6, turn_id: "stale"}, old)
      assert {:ok, pending} = LongRunning.submit(app, "Outstanding")
      assert {:error, :pending_turn} = LongRunning.compact(app, 2, rejected)
      assert {:ok, _result} = AgentServer.await(pending, 15_000)
      assert {:ok, _} = LongRunning.recover(app)
      assert %{through: 1, text: "Approved"} = Transcript.summary(app.table)
    end)
  end

  test "recovers a reply after caller loss, before or after the archive write", %{tmp_dir: path} do
    with_app(path, fn app, _database ->
      assert {:ok, original_server} = Jido.resolve_agent(app.instance, app.address)

      for number <- 1..2 do
        task =
          Task.async(fn ->
            assert {:ok, pending} = LongRunning.submit(app, "Keep this committed result")
            assert {:ok, %{status: :committed}} = AgentServer.await(pending, 15_000)
            pending.turn_id
          end)

        turn_id = Task.await(task, 20_000)
        assert {:error, {:pending_turn, ^turn_id}} = LongRunning.submit(app, "Wait for recovery")
        assert {:ok, %{reply: %{data: reply}}} = Jido.turn_result(app.instance, app.address, turn_id)
        record = %{number: number, turn_id: turn_id, status: reply.status, entries: reply.session_entries}
        assert {:error, :not_found} = Transcript.read(app.table, number)

        if number == 2 do
          assert :ok = Transcript.append(app.table, record)
          assert {:error, :conflicting_turn} = Transcript.append(app.table, %{record | entries: []})
        end

        assert {:ok, ^record} = LongRunning.recover(app)
        assert {:error, :not_found} = Transcript.pending(app.table)
        assert Transcript.count(app.table) == number
        assert {:error, :not_found} = Jido.turn_result(app.instance, app.address, turn_id)
      end

      assert {:ok, restored} = Jido.resolve_agent(app.instance, app.address)
      refute restored == original_server
      assert %{agent_revision: 2, agent: %{state: %{session: nil}}} = AgentServer.snapshot(restored)
      assert {:ok, %{number: 3}} = LongRunning.ask(app, "Continue on the same address")

      assert :ok = Transcript.reserve(app.table, %{number: 4, turn_id: "unknown"})
      assert {:error, {:unresolved_turn, "unknown"}} = LongRunning.recover(app)
      assert {:error, {:pending_turn, "unknown"}} = LongRunning.submit(app, "Do not retry blindly")
    end)
  end

  test "the Session limit rejects a whole Turn and recall can page its full message", %{tmp_dir: path} do
    with_app(path, fn app, _database ->
      content = String.duplicate("é", 7_000)

      session = Session.new()
      {:ok, session} = Projection.append(session, %{role: :user, content: content}, %{run_id: "large"})
      session = Projection.observe(session, :ai_request_outcome, %{status: :completed}, %{run_id: "large"})
      assert :ok = Transcript.reserve(app.table, %{number: 1, turn_id: "large"})
      entries = Enum.map(session.thread.entries, &Thread.Entry.encode/1)
      assert :ok = Transcript.append(app.table, %{number: 1, turn_id: "large", status: :completed, entries: entries})

      assert {:error, {:session_too_large, _, 12_000}} = LongRunning.window(app)

      context = %{transcript_table: app.table}
      assert {:ok, %{excerpt: first, next_offset: next}} = Jido.Exec.run(RecallTurn, %{number: 1}, context)
      assert is_integer(next)
      assert byte_size(first) <= 512 and String.valid?(first)
      assert {:ok, %{excerpt: second}} = Jido.Exec.run(RecallTurn, %{number: 1, offset: next}, context)
      assert byte_size(second) <= 512 and String.valid?(second)

      assert first <> second ==
               String.byte_slice(JSON.encode!(hd(session.thread.entries).payload), 0, byte_size(first <> second))
    end)
  end

  defmodule PausedClient do
    @behaviour Jido.AI.InferenceClient

    for {name, arity} <- Jido.AI.InferenceClient.behaviour_info(:callbacks), name != :generate_text do
      args = Macro.generate_arguments(arity, __MODULE__)
      @impl true
      defdelegate unquote(name)(unquote_splicing(args)), to: OfflineClient
    end

    @impl true
    def generate_text(model, context, options) do
      send(__MODULE__, {:model_started, self()})

      receive do
        :continue -> OfflineClient.generate_text(model, context, options)
      after
        15_000 -> raise "model fixture did not resume"
      end
    end
  end

  test "a caller timeout cannot release the pending Turn", %{tmp_dir: path} do
    with_app(path, fn app, _ ->
      Process.register(self(), PausedClient)
      assert {:ok, pending} = LongRunning.submit(%{app | inference: PausedClient}, "Pause")
      id = pending.turn_id
      assert_receive {:model_started, client}, 15_000
      assert {:error, :timeout} = AgentServer.await(pending, 0)
      assert {:error, {:unresolved_turn, ^id}} = LongRunning.recover(app)
      assert {:error, {:pending_turn, ^id}} = LongRunning.submit(app, "Retry")
      send(client, :continue)
      assert {:ok, %{status: :committed}} = AgentServer.await(pending, 15_000)
      assert {:ok, %{number: 1, turn_id: ^id}} = LongRunning.recover(app)
      assert Transcript.count(app.table) == 1
    end)
  end

  test "a tool review keeps the original reservation through approval", %{tmp_dir: path} do
    with_app(path, fn app, _ ->
      assert {:ok, %{number: 1}} = LongRunning.ask(app, "Source")
      assert {:ok, pending} = LongRunning.submit(Map.put(app, :review_tools, true), "Recall turn 1")
      id = pending.turn_id
      assert {:ok, %{status: :waiting, turn_id: waiting_id}} = AgentServer.await(pending, 15_000)
      assert {:error, {:pending_turn, ^id}} = LongRunning.submit(app, "Overlap")
      assert {:error, :not_found} = Transcript.read(app.table, 2)
      assert {:ok, pid} = Jido.resolve_agent(app.instance, app.address)
      assert %{work_state: :waiting, waits: [wait]} = AgentServer.status(pid)
      option = Enum.find(wait.options, &(&1.name == "approved"))
      approval = Jido.Signal.new!("jido.ai.review.approved", option.match, source: "/tests")
      assert {:ok, %{status: :committed, turn_id: resumed_id}} = AgentServer.call(pid, approval, 15_000)
      refute waiting_id == id
      refute resumed_id == id
      assert {:error, :not_found} = Jido.turn_result(app.instance, app.address, id)
      assert {:error, :not_found} = Jido.turn_result(app.instance, app.address, {:chain, waiting_id})
      assert {:ok, %{turn_id: ^resumed_id}} = Jido.turn_result(app.instance, app.address, {:chain, id})
      assert {:ok, %{number: 2, turn_id: ^id, terminal_turn_id: ^resumed_id} = record} = LongRunning.recover(app)
      assert {:error, :not_found} = Jido.turn_result(app.instance, app.address, {:chain, id})
      assert archived_tool_output(record)["excerpt"] =~ "Source"
      assert {:ok, _} = LongRunning.window(app)
    end)
  end

  test "only one caller can reserve a revision and a stale caller cannot overwrite it", %{tmp_dir: path} do
    with_app(path, fn app, _database ->
      results =
        1..4
        |> Task.async_stream(
          fn n ->
            with {:ok, pending} <- LongRunning.submit(app, "Request #{n}") do
              assert {:ok, %{status: :committed}} = AgentServer.await(pending, 15_000)
              {:ok, pending.turn_id}
            end
          end,
          max_concurrency: 4,
          timeout: 20_000
        )
        |> Enum.map(fn {:ok, result} -> result end)

      assert [old_id] = for({:ok, id} <- results, do: id)
      assert Enum.count(results, &match?({:error, _}, &1)) == 3
      assert {:ok, %{number: 1}} = LongRunning.recover(app)
      assert {:error, :stale_revision} = Transcript.reserve(app.table, %{turn_id: "stale", number: 1})
      assert :ok = Transcript.reserve(app.table, %{turn_id: "next", number: 2})
      assert {:error, :conflicting_turn} = Transcript.clear_pending(app.table, old_id)
      assert {:ok, %{turn_id: "next"}} = Transcript.pending(app.table)
    end)
  end

  test "one archive is bound to one address and skips non-completed runs", %{tmp_dir: path} do
    with_app(path, fn app, _database ->
      assert {:ok, %{number: 1}} = LongRunning.ask(app, "Keep")
      other = %{app | address: %{app.address | partition: "another-tenant"}}
      assert {:error, :wrong_conversation} = LongRunning.window(other)
      assert {:error, :wrong_conversation} = LongRunning.recover(other)

      for n <- 2..65 do
        request = %{number: n, turn_id: "skip-#{n}"}
        status = if rem(n, 2) == 0, do: :failed, else: :blocked
        assert :ok = Transcript.reserve(app.table, request)
        assert :ok = Transcript.append(app.table, Map.merge(request, %{entries: [], status: status}))
        assert :ok = Transcript.clear_pending(app.table, request.turn_id)
      end

      assert {:ok, %{status: :blocked}} = Transcript.read(app.table, 65)
      assert {:ok, window} = LongRunning.window(app)
      assert {:ok, messages} = Projection.messages(window)
      assert user_messages(messages) == ["Keep"]

      manual = %{app | compaction: :manual}

      assert :ok =
               LongRunning.compact(manual, 3, fn _, [first, failed, blocked] ->
                 assert first.turn == 1
                 assert %{status: :failed, messages: []} = failed
                 assert %{status: :blocked, messages: []} = blocked
                 {:ok, "Note"}
               end)

      assert {:ok, summarized} = LongRunning.window(manual)
      assert {:ok, [only]} = Projection.messages(summarized)
      assert only.content =~ "Note"
      assert %{through: 3} = Transcript.summary(app.table)
    end)
  end

  defp with_app(path, run) do
    instance = __MODULE__
    namespace = "example/long-running/test"
    database = Path.join(path, "test.dets")
    address = Jido.Agent.Address.new!(namespace: namespace, id: "conversation")
    {:ok, table} = Transcript.open(__MODULE__, database, address)

    try do
      start_supervised!({Jido, name: instance, namespace: namespace, persistence: {Jido.Persistence.File, path: path}})
      assert {:ok, ^address} = Jido.create_agent(instance, address, Agent)
      assert {:ok, _server} = Jido.activate_agent(instance, address)

      run.(
        %{instance: instance, address: address, table: table, inference: OfflineClient, compaction: :deterministic},
        database
      )
    after
      :ok = Transcript.close(table)
    end
  end

  defp provider_options(record) do
    for entry <- record.entries,
        {:ok, %{kind: :ai_model_attempt, payload: attempt}} <- [Thread.Entry.decode(entry)] do
      snapshot = Jido.AI.Context.Snapshot.decode!(attempt["context"]["before"])
      get_in(snapshot, ["request", "options", "provider_options"])
    end
  end

  defp kinds(record) do
    for entry <- record.entries do
      {:ok, decoded} = Thread.Entry.decode(entry)
      decoded.kind
    end
  end

  defp user_messages(messages), do: for(message <- messages, message.role == :user, do: message.content)

  defp archived_tool_output(record) do
    Enum.find_value(record.entries, fn entry ->
      {:ok, decoded} = Thread.Entry.decode(entry)
      if decoded.kind == :ai_message and decoded.payload["role"] == "tool", do: decoded.payload["output"]
    end)
  end
end
