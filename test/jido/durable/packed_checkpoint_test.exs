defmodule Jido.Durable.PackedCheckpointTest do
  use Covenant.Case, component: "jido.durable", async: true

  alias Jido.Durable
  alias Jido.Persistence.ContinuationStore
  alias Jido.Persistence.Ecto, as: EctoStore

  defmodule Repo do
    use Ecto.Repo, otp_app: :jido, adapter: Ecto.Adapters.SQLite3, log: false

    defoverridable insert_all: 3

    def insert_all(schema, rows, opts) do
      insert = fn -> super(schema, rows, opts) end

      case :ets.lookup(__MODULE__, :hook) do
        [{:hook, n, hook}] ->
          if :ets.update_counter(__MODULE__, :count, 1) == n, do: hook.(insert), else: insert.()

        [] ->
          insert.()
      end
    end

    def intercept_insert(n, hook) do
      :ets.insert(__MODULE__, [{:count, 0}, {:hook, n, hook}])
    end

    def lose_reply(n) do
      intercept_insert(n, fn insert ->
        {1, _} = insert.()
        :ets.insert(__MODULE__, {:lost, n})
        raise DBConnection.ConnectionError, message: "lost checkpoint reply"
      end)
    end
  end

  defmodule Add do
    use Jido.Action, name: "packed_checkpoint_add"

    @impl true
    def run(%{value: value}, _context), do: {:ok, %{value: value + 1}}
  end

  defmodule OneAction do
    use Jido.Flow, name: "packed_checkpoint_one_action"

    flow do
      step "first", action: Add, params: %{value: input(:value)}
      output result("first")
    end
  end

  defmodule TwoActions do
    use Jido.Flow, name: "packed_checkpoint_two_actions"

    flow do
      step "first", action: Add, params: %{value: input(:value)}
      step "second", action: Add, params: result("first")
      output result("second")
    end
  end

  defmodule Payload do
    use Jido.Action, name: "packed_checkpoint_payload"

    @impl true
    def run(%{step: step, value: value}, _context) do
      send(Jido.Durable.PackedCheckpointTest, {:visit, step})

      result =
        case step do
          :produce -> :binary.copy("x", value)
          :measure -> byte_size(value)
          :finish -> value
        end

      {:ok, %{value: result}}
    end
  end

  defmodule PayloadFlow do
    use Jido.Flow, name: "packed_checkpoint_payload_flow"

    flow do
      step "produce", action: Payload, params: %{step: :produce, value: input(:size)}
      step "measure", action: Payload, params: %{step: :measure, value: result("produce", :value)}
      step "finish", action: Payload, params: %{step: :finish, value: result("measure", :value)}
      output result("finish")
    end
  end

  defmodule Visit do
    use Jido.Action, name: "packed_checkpoint_visit"

    @impl true
    def run(%{index: index, value: value}, _context) do
      send(Jido.Durable.PackedCheckpointTest, {:visit, index, :ets.lookup_element(Repo, :count, 2)})
      {:ok, %{value: value + index}}
    end
  end

  defmodule WaitFlow do
    use Jido.Flow, name: "packed_checkpoint_wait"

    flow do
      await "approve", event: "packed.approved"
      output result("approve")
    end
  end

  defmodule ReadHistory do
    use Jido.Action, name: "packed_checkpoint_read_history"

    @impl true
    def run(%{document: document, approval: %{value: true}}, _context) do
      with {:ok, session} <- Jido.Session.decode(document) do
        {:ok, %{entries: length(session.thread.entries), last: List.last(session.thread.entries).payload}}
      end
    end
  end

  defmodule HistoryFlow do
    use Jido.Flow, name: "packed_checkpoint_history"

    flow do
      await "approve", event: "packed.approved"
      step "read", action: ReadHistory, params: %{document: input(:document), approval: result("approve")}
      output result("read")
    end
  end

  defmodule Observe do
    use Jido.Action, name: "packed_checkpoint_observe"

    @impl true
    def run(%{step: step}, _context) do
      send(Jido.Durable.PackedCheckpointTest, {:action, step, self()})

      if step == 2 do
        receive do
          :continue -> :ok
        after
          5_000 -> raise "packed checkpoint test did not release step two"
        end
      end

      {:ok, %{step: step}}
    end
  end

  defmodule RecoveryFlow do
    use Jido.Flow, name: "packed_checkpoint_recover"

    flow do
      step "first", action: Observe, params: %{step: input(:step)}
      step "second", action: Observe, params: %{step: 2, previous: result("first")}
      output result("second")
    end
  end

  setup do
    :ets.new(Repo, [:named_table, :public])
    start_supervised!({Repo, database: ":memory:", pool_size: 1, journal_mode: :memory, temp_store: :memory})

    Ecto.Adapters.SQL.query!(
      Repo,
      "CREATE TABLE jido_persistence_records (key BLOB PRIMARY KEY, value BLOB NOT NULL, write_token BLOB NOT NULL)"
    )

    :ok
  end

  @tag obligation: "jido.durable.I5"
  test "a pending separate deletion still reserves the ID after switching to packed" do
    instance = start_instance(:packed_delete_interrupted, :separate)
    input = signal(%{value: 1})
    assert {:ok, %{state: :completed, ref: ref}} = Durable.start(instance, OneAction, input)

    Ecto.Adapters.SQL.query!(Repo, """
    CREATE TRIGGER keep_index BEFORE DELETE ON jido_persistence_records
    WHEN CAST(OLD.key AS TEXT) LIKE 'jido:execution:v3:%:facts:index'
    BEGIN SELECT RAISE(ABORT, 'keep index'); END
    """)

    assert {:error, _} = Durable.delete(instance, ref)
    assert execution_rows() == 1
    Ecto.Adapters.SQL.query!(Repo, "DROP TRIGGER keep_index")
    stop_supervised!(instance)
    start_instance(instance, :packed)
    assert {:error, :deletion_pending} = Durable.start(instance, OneAction, input)
    assert :ok = Durable.delete(instance, ref)
    assert execution_rows() == 0
    assert {:ok, %{state: :completed, ref: ^ref}} = Durable.start(instance, OneAction, input)
    assert :ok = Durable.delete(instance, ref)
  end

  @tag obligation: "jido.durable.I5"
  test "delete removes only the finished packed execution after a change of layout" do
    instance = start_instance(:packed_delete, :packed)
    assert {:ok, %{state: :waiting, ref: waiting}} = Durable.start(instance, WaitFlow, signal(%{}))
    remaining = execution_rows()
    assert remaining > 0
    assert {:ok, %{state: :completed, ref: done}} = Durable.start(instance, TwoActions, signal(%{value: 1}))
    assert execution_rows() > remaining
    stop_supervised!(instance)
    start_instance(instance, :separate)

    assert {:error, :not_finished} = Durable.delete(instance, waiting)
    assert {:ok, %{value: 3}} = Durable.result(instance, done)
    assert {:ok, %{"DELETE" => 1}} = queries(fn -> Durable.delete(instance, done) end)
    assert execution_rows() == remaining
    assert {:error, :not_found} = Durable.delete(instance, done)
    assert {:error, :not_found} = Durable.status(instance, done)
    assert {:ok, %{state: :waiting}} = Durable.status(instance, waiting)
  end

  @tag obligation: "jido.durable.I6"
  test "competing packed tool receipts keep both results without invoking either tool again" do
    instance = start_instance(:packed_test_receipts, :packed)
    {:ok, ref} = Durable.ref(instance, "two-tools")
    id = Jido.Durable.Ref.execution_id(ref)
    {:ok, profile} = Jido.Persistence.resolve_config(:inherit, instance)
    packed = ContinuationStore.Packed.profile(profile, "receipt-test")
    assert :ok = ContinuationStore.register(instance, id, packed)
    recorder = ContinuationStore.tool_recorder(instance, id)
    handler = {__MODULE__, make_ref()}
    event = Repo.config()[:telemetry_prefix] ++ [:query]
    :ok = :telemetry.attach(handler, event, &__MODULE__.pause_after_read/4, self())
    on_exit(fn -> :telemetry.detach(handler) end)
    owner = self()

    tasks =
      for slot <- ["a", "b"] do
        Task.async(fn ->
          recorder.(slot, %{slot: slot}, fn ->
            send(owner, {:ran, slot})
            Process.put(:pause_after_read, true)
            {%{normalized: %{status: :ok, model_content: slot}}, []}
          end)
        end)
      end

    # Both transactions have read the same next ordinal. Release one at a time.
    for task <- tasks do
      pid = task.pid
      assert_receive {:snapshot, ^pid}, 2_000
    end

    for {task, slot} <- Enum.zip(tasks, ["a", "b"]) do
      send(task.pid, :commit)
      assert {:ok, {%{normalized: %{model_content: ^slot}}, []}} = Task.await(task)
      assert_received {:ran, ^slot}
    end

    refute_received {:ran, _}
    assert :ok = ContinuationStore.release_registration(instance, id)
    assert :ok = ContinuationStore.register(instance, id, packed)

    for slot <- ["a", "b"] do
      assert {:ok, {%{normalized: %{model_content: ^slot}}, []}} =
               recorder.(slot, %{slot: slot}, fn -> flunk("replayed tool") end)

      assert {:error, :tool_call_changed_on_replay} =
               recorder.(slot, %{slot: "changed"}, fn -> flunk("changed tool") end)
    end
  end

  def pause_after_read(_event, _measurements, %{query: "SELECT" <> _}, owner) do
    if Process.delete(:pause_after_read) do
      send(owner, {:snapshot, self()})

      receive do
        :commit -> :ok
      after
        5_000 -> raise "receipt was not released"
      end
    end
  end

  def pause_after_read(_event, _measurements, _metadata, _owner), do: :ok

  @tag obligation: "jido.durable.I6"
  test "a retry admits the input once after a lost metadata, build or input reply" do
    instance = start_instance(:packed_lost_start, :packed)

    for insert <- 1..3 do
      input = signal(%{value: 1})
      before = execution_rows()
      Repo.lose_reply(insert)

      case insert do
        1 -> assert {:error, {:indeterminate, _}} = Durable.start(instance, OneAction, input)
        _ -> assert {:error, {:persistence_failed, {:indeterminate, _}}} = Durable.start(instance, OneAction, input)
      end

      assert execution_rows() == before + insert
      assert {:ok, %{state: :completed, ref: ref}} = Durable.start(instance, OneAction, input)
      assert {:ok, %{value: 2}} = Durable.result(instance, ref)
      assert execution_rows() == before + 8
    end
  end

  @tag obligation: "jido.durable.I1"
  test "a caller retains ownership until it exits after the first insert" do
    instance = start_instance(:packed_kill_root, :packed)
    input = signal(%{value: 42})
    {:ok, ref} = Durable.ref(instance, input.id)
    parent = self()

    Repo.intercept_insert(1, fn insert ->
      {1, _} = insert.()
      send(parent, :metadata_saved)
      Jido.Test.Case.await_cancellation(parent)
    end)

    {owner, monitor} = spawn_monitor(fn -> Durable.start(instance, OneAction, input) end)

    try do
      assert_receive :metadata_saved, 3_000
      assert {:error, :execution_busy} = Durable.start(instance, OneAction, input)
      assert {:error, :execution_busy} = Durable.resume(instance, ref)
      assert {:error, :execution_busy} = Durable.delete(instance, ref)
    after
      Process.exit(owner, :kill)
    end

    assert_receive {:DOWN, ^monitor, :process, ^owner, :killed}, 3_000
    assert execution_rows() == 1
    assert {:ok, %{ref: ^ref, state: :completed}} = Durable.start(instance, OneAction, input)
    assert {:ok, %{value: 43}} = Durable.result(instance, ref)
    assert execution_rows() == 8
  end

  @tag obligation: "jido.durable.I6"
  test "a duplicate start checks the stored input and definition until deletion" do
    instance = start_instance(:packed_reuse, :packed)
    input = signal(%{value: 4})
    changed = %{input | data: %{value: 8}}

    assert {:ok, %{ref: ref, state: :completed}} = Durable.start(instance, OneAction, input)
    assert {:ok, %{ref: ^ref, state: :completed}} = Durable.start(instance, OneAction, input)
    assert {:error, :execution_input_changed} = Durable.start(instance, OneAction, changed)
    assert {:error, :execution_definition_changed} = Durable.start(instance, TwoActions, input)
    assert execution_rows() == 8
    assert {:ok, %{value: 5}} = Durable.result(instance, ref)

    assert :ok = Durable.delete(instance, ref)
    assert {:error, :not_found} = Durable.result(instance, ref)
    assert {:ok, %{ref: ^ref, state: :completed}} = Durable.start(instance, OneAction, changed)
    assert {:ok, %{value: 9}} = Durable.result(instance, ref)
  end

  @tag obligation: "jido.durable.I6"
  test "a lost reply to the final idle save does not append the same events twice" do
    instance = start_instance(:packed_lost_final, :packed)
    Repo.lose_reply(8)

    assert {:ok, %{state: :completed, ref: ref}} = Durable.start(instance, OneAction, signal(%{value: 1}))
    assert execution_rows() == 8
    assert {:ok, %{state: :completed}} = Durable.resume(instance, ref)
    assert {:ok, %{value: 2}} = Durable.result(instance, ref)
    assert execution_rows() == 8
  end

  @tag obligation: "jido.durable.I6"
  test "a new owner recovers a committed Action after the insert reply is lost" do
    Process.register(self(), __MODULE__)
    instance = start_instance(:packed_lost_action, :packed)
    input = signal(%{step: 1})
    {:ok, ref} = Durable.ref(instance, input.id)
    Repo.lose_reply(6)

    assert {:error, {:persistence_failed, {:indeterminate, _}}} = Durable.start(instance, RecoveryFlow, input)
    assert_received {:action, 1, _}
    refute_received {:action, 2, _}
    assert execution_rows() == 6

    task = Task.async(fn -> Durable.resume(instance, ref) end)
    assert_receive {:action, 2, pid}, 2_000
    send(pid, :continue)
    assert {:ok, %{state: :completed}} = Task.await(task)
    refute_received {:action, _, _}
    assert {:ok, %{step: 2}} = Durable.result(instance, ref)
    assert execution_rows() == 10
  end

  @tag obligation: "jido.durable.I6"
  test "a receipt that wins the worker's next row survives checkpoint retry and replay" do
    instance = start_instance(:packed_worker_receipt, :packed)
    input = signal(%{value: 1})
    {:ok, ref} = Durable.ref(instance, input.id)
    id = Durable.Ref.execution_id(ref)
    recorder = ContinuationStore.tool_recorder(instance, id)
    result = {%{normalized: %{status: :ok, model_content: "done"}}, []}
    owner = self()

    Repo.intercept_insert(6, fn insert ->
      send(owner, {:ready, self()})

      receive do
        :commit -> insert.()
      after
        5_000 -> raise "worker was not released"
      end
    end)

    task = Task.async(fn -> Durable.start(instance, OneAction, input) end)
    assert_receive {:ready, worker}, 2_000
    assert {:ok, ^result} = recorder.("lookup", %{id: 1}, fn -> result end)
    send(worker, :commit)
    assert {:ok, %{state: :completed, ref: ^ref}} = Task.await(task)
    assert execution_rows() == 9
    assert {:ok, %{value: 2}} = Durable.result(instance, ref)

    {:ok, profile} = Jido.Persistence.resolve_config(:inherit, instance)
    {:ok, packed} = ContinuationStore.direct_profile(profile, id, {:jido_durable, 1, :execution}, :write)
    assert :ok = ContinuationStore.register(instance, id, packed)
    assert {:ok, ^result} = recorder.("lookup", %{id: 1}, fn -> flunk("replayed tool") end)
    assert {:error, :tool_call_changed_on_replay} = recorder.("lookup", %{id: 2}, fn -> flunk("changed tool") end)
  end

  @tag obligation: "jido.durable.I6"
  test "a lost reply cannot confirm another writer's identical bytes" do
    instance = start_instance(:packed_lost_replaced, :packed)
    input = signal(%{value: 1})
    {:ok, ref} = Durable.ref(instance, input.id)

    Repo.intercept_insert(8, fn insert ->
      {1, _} = insert.()
      replace_last_token()
      raise DBConnection.ConnectionError, message: "lost checkpoint reply"
    end)

    assert {:error, {:persistence_failed, {:indeterminate, _}}} = Durable.start(instance, OneAction, input)
    assert execution_rows() == 8
    assert {:ok, %{state: :completed}} = Durable.resume(instance, ref)
    assert {:ok, %{value: 2}} = Durable.result(instance, ref)
    assert execution_rows() == 8
  end

  @tag obligation: "jido.durable.I6"
  test "a worker cannot merge a competing workflow batch" do
    instance = start_instance(:packed_competing_batch, :packed)
    input = signal(%{value: 1})
    {:ok, ref} = Durable.ref(instance, input.id)

    Repo.intercept_insert(6, fn insert ->
      {1, _} = insert.()
      insert.()
    end)

    assert {:error, {:persistence_failed, :conflict}} = Durable.start(instance, OneAction, input)
    assert execution_rows() == 6
    assert {:ok, %{state: :completed}} = Durable.resume(instance, ref)
    assert {:ok, %{value: 2}} = Durable.result(instance, ref)
    assert execution_rows() == 8
  end

  @tag obligation: "jido.durable.I6"
  test "a worker cannot create a graph without its execution metadata" do
    instance = start_instance(:packed_missing_root, :packed)
    {:ok, profile} = Jido.Persistence.resolve_config(:inherit, instance)
    packed = ContinuationStore.Packed.profile(profile, "missing-root")

    assert {:error, :invalid_execution_checkpoint} =
             ContinuationStore.Packed.checkpoint(packed, fn -> flunk("staged a graph without metadata") end)
  end

  @tag obligation: "jido.durable.I6"
  test "the first worker insert checks the token of the metadata it created" do
    assert_replaced_predecessor_rejected(2)
  end

  @tag obligation: "jido.durable.I6"
  test "a worker cannot append after replacement of the preceding checkpoint" do
    assert_replaced_predecessor_rejected(6)
  end

  @tag obligation: "jido.durable.I6"
  test "a new packed execution reads once for status and once for the result" do
    separate = start_instance(:packed_test_separate, :separate)
    packed = start_instance(:packed_test_packed, :packed)

    for {flow, result, separate_rows, separate_writes, packed_writes} <-
          [{OneAction, 2, 19, 34, 8}, {TwoActions, 3, 26, 48, 10}] do
      before = execution_rows()
      input = signal(%{value: 1})

      {{:ok, %{state: :completed}}, legacy} =
        queries(fn -> Durable.start(separate, flow, input) end)

      assert write_count(legacy) == separate_writes
      assert execution_rows() - before == separate_rows

      {{:ok, %{state: :completed, ref: ref}}, compact} =
        queries(fn -> Durable.start(packed, flow, input) end)

      assert write_count(compact) == packed_writes
      assert compact["INSERT"] == packed_writes
      assert compact["SELECT"] == 1
      assert compact["rows"] == packed_writes
      assert Map.get(compact, "DELETE", 0) == 0
      assert execution_rows() - before == separate_rows + packed_writes

      assert {{:ok, %{value: ^result}}, %{"SELECT" => 1, "rows" => ^packed_writes}} =
               queries(fn -> Durable.result(packed, ref) end)
    end
  end

  @tag obligation: "jido.durable.I6"
  test "one query reads all committed checkpoints as the chain grows" do
    instance = start_instance(:packed_test_growth, :packed)

    for size <- [8, 10, 16, 32] do
      flow = chain(size, Add)
      writes = 2 * size + 6

      assert {{:ok, %{state: :completed, ref: ref}}, %{"INSERT" => ^writes, "SELECT" => 1, "rows" => ^writes}} =
               queries(fn -> Durable.start(instance, flow, signal(%{value: 0})) end)

      assert {{:ok, %{value: ^size}}, %{"SELECT" => 1, "rows" => ^writes}} =
               queries(fn -> Durable.result(instance, ref) end)
    end
  end

  @tag obligation: "jido.durable.I6"
  test "a ready sibling preserves the Action boundaries on both sides of the join ordering limit" do
    Process.register(self(), __MODULE__)
    instance = start_instance(:packed_branch, :packed)

    # Both chains have more than 32 joins. Only the larger graph exceeds 128 vertices.
    for size <- [34, 44] do
      sibling = size + 1
      flow = branched_chain(size, sibling)
      Repo.intercept_insert(1, fn insert -> insert.() end)

      assert {:ok, %{state: :completed, ref: ref}} = Durable.start(instance, flow, signal(%{value: 0}))
      assert {:ok, %{chain: total, sibling: other}} = Durable.result(instance, ref)
      assert total == div(size * (size + 1), 2)
      assert other == 1 + sibling

      # Each dependent Action needs the previous result and its own binding.
      # Extra routing saves and the order of independent branches can vary.
      assert_received {:visit, 1, first}
      assert_received {:visit, ^sibling, branch}
      assert branch >= first + 2

      for i <- 2..size, reduce: first do
        previous ->
          assert_received {:visit, ^i, current}
          assert current >= previous + 2
          current
      end

      assert {:ok, %{state: :completed}} = Durable.resume(instance, ref)
      refute_received {:visit, _, _}
    end
  end

  @tag obligation: "jido.durable.I6"
  test "a missing metadata row does not make a range with checkpoints available for reuse" do
    instance = start_instance(:packed_orphaned_suffix, :packed)
    input = signal(%{value: 1})
    assert {:ok, %{state: :completed, ref: ref}} = Durable.start(instance, OneAction, input)
    [metadata, _next] = first_two_keys()
    assert :ok = EctoStore.delete(metadata, repo: Repo)

    assert {:error, :invalid_execution_checkpoint} = Durable.start(instance, OneAction, input)
    assert {:error, :invalid_execution_checkpoint} = Durable.result(instance, ref)
    stop_supervised!(instance)
    start_instance(instance, :separate)
    assert {:error, :invalid_execution_checkpoint} = Durable.start(instance, OneAction, input)
    assert execution_rows() == 7
  end

  @tag obligation: "jido.durable.I6"
  test "start reads back the full range before it reports completion" do
    instance = start_instance(:packed_final_gap, :packed)

    Repo.intercept_insert(8, fn insert ->
      {1, _} = reply = insert.()
      [_metadata, graph] = first_two_keys()
      :ok = EctoStore.delete(graph, repo: Repo)
      reply
    end)

    assert {:error, :invalid_execution_checkpoint} = Durable.start(instance, OneAction, signal(%{value: 1}))
    assert execution_rows() == 7
  end

  @tag obligation: "jido.durable.I6"
  test "packed mode requires Ecto and detects a missing checkpoint", _context do
    assert {:error, {:packed_execution_requires_ecto, Jido.Persistence.ETS}} =
             Jido.Persistence.Config.open(
               store: {Jido.Persistence.ETS, table: :packed_invalid},
               direct_execution_layout: :packed
             )

    instance = start_instance(:packed_test_gap, :packed)
    assert {:ok, %{ref: ref}} = Durable.start(instance, OneAction, signal(%{value: 1}))

    [first, second] = first_two_keys()
    assert {:ok, profile} = Jido.Persistence.resolve_config(:inherit, instance)
    assert {:ok, %{kind: "packed_checkpoint", changed: n}} = Jido.Persistence.Inspector.read(profile, first)
    assert n > 0
    assert :ok = EctoStore.delete(second, repo: Repo)
    assert {:error, :not_found} = EctoStore.get(second, repo: Repo)
    assert {:error, :invalid_execution_checkpoint} = Durable.result(instance, ref)
    assert {:error, :invalid_execution_checkpoint} = Durable.resume(instance, ref)
  end

  @tag obligation: "jido.durable.I6"
  test "each execution keeps its stored layout across configuration changes" do
    instance = start_instance(:packed_test_restart, :separate)
    input = signal(%{value: 1})
    {:ok, %{ref: legacy}} = Durable.start(instance, OneAction, input)
    count = execution_rows()
    stop_supervised!(instance)

    start_instance(instance, :packed)
    assert {:ok, %{state: :completed, ref: ^legacy}} = Durable.start(instance, OneAction, input)
    assert {:error, :execution_input_changed} = Durable.start(instance, OneAction, %{input | data: %{value: 7}})
    assert {:ok, %{value: 2}} = Durable.result(instance, legacy)
    assert execution_rows() == count
    {:ok, %{state: :waiting, ref: ref, waits: [%{id: wait}]}} = Durable.start(instance, WaitFlow, signal(%{}))
    stop_supervised!(instance)

    start_instance(instance, :separate)
    approval = Jido.Signal.new!("packed.approved", %{value: 2}, source: "/test/packed")
    assert {:ok, %{state: :completed}} = Durable.signal(instance, ref, wait, approval)
    assert {:ok, %{state: :completed}} = Durable.signal(instance, ref, wait, approval)

    assert {:error, %{details: %{reason: :conflicting_input_id}}} =
             Durable.signal(instance, ref, wait, %{approval | data: %{value: 3}})

    assert {:ok, %{value: 2}} = Durable.result(instance, ref)
  end

  @tag obligation: "jido.durable.I6"
  test "a Session beyond the Runic item limit survives a packed wait and restart" do
    entries = for i <- 1..100, do: %{kind: :note, payload: %{index: i, values: List.duplicate(i, 1_000)}}
    history = Jido.Session.new(id: "packed", now: 10) |> Jido.Session.append(entries)
    assert {:ok, document} = Jido.Session.encode_for_runic(history)
    assert_raise Runic.Identity.CanonicalError, fn -> Runic.Identity.Canonical.encode!(document) end

    instance = start_instance(:packed_test_history, :packed)

    assert {:ok, %{state: :waiting, ref: ref, waits: [%{id: wait}]}} =
             Durable.start(instance, HistoryFlow, signal(%{document: document}))

    stop_supervised!(instance)
    start_instance(instance, :separate)
    approval = Jido.Signal.new!("packed.approved", %{value: true}, source: "/test/packed")
    assert {:ok, %{state: :completed}} = Durable.signal(instance, ref, wait, approval)
    assert {:ok, %{entries: 100, last: last}} = Durable.result(instance, ref)
    assert last == List.last(entries).payload
  end

  @tag obligation: "jido.durable.I6"
  test "a new owner resumes the packed checkpoint after the caller exits" do
    Process.register(self(), __MODULE__)
    instance = start_instance(:packed_test_recovery, :packed)
    input = signal(%{step: 1})
    {:ok, ref} = Durable.ref(instance, input.id)

    {caller, monitor} = spawn_monitor(fn -> Durable.start(instance, RecoveryFlow, input) end)
    assert_receive {:action, 1, _pid}, 2_000
    assert_receive {:action, 2, _pid}, 2_000
    Process.exit(caller, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^caller, :killed}, 2_000

    next = Task.async(fn -> Durable.resume(instance, ref) end)
    assert_receive {:action, 2, pid}, 2_000
    send(pid, :continue)
    assert {:ok, %{state: :completed}} = Task.await(next)
    refute_received {:action, 1, _pid}
    assert {:ok, %{step: 2}} = Durable.result(instance, ref)
  end

  @tag obligation: "jido.durable.I6"
  test "a rejected checkpoint leaves the last committed record readable" do
    instance = start_instance(:packed_test_rejected_write, :packed)
    input = signal(%{value: 1})
    {:ok, ref} = Durable.ref(instance, input.id)

    Ecto.Adapters.SQL.query!(Repo, """
    CREATE TRIGGER reject_checkpoint BEFORE INSERT ON jido_persistence_records
    WHEN CAST(NEW.key AS TEXT) LIKE 'jido:execution:v3:%' AND instr(NEW.key, X'00') > 0
    BEGIN SELECT RAISE(ABORT, 'reject checkpoint'); END
    """)

    assert {:error, _reason} = Durable.start(instance, OneAction, input)
    assert execution_rows() == 1
    assert {:error, :not_found} = Durable.result(instance, ref)
    Ecto.Adapters.SQL.query!(Repo, "DROP TRIGGER reject_checkpoint")

    assert {:ok, %{state: :completed, ref: ^ref}} = Durable.start(instance, OneAction, input)
    assert {:ok, %{value: 2}} = Durable.result(instance, ref)
    assert execution_rows() == 8
  end

  @tag obligation: "jido.durable.I6"
  test "ten Actions use 26 packed inserts and recover at every lost reply" do
    Process.register(self(), __MODULE__)
    instance = start_instance(:packed_lost_chain, :packed)
    flow = chain(10, Visit)
    # Four setup records, then a binding and a result per Action, then binding and output.
    visits = for i <- 1..10, do: {:visit, i, 3 + 2 * i}

    for lost <- 1..26 do
      before = execution_rows()
      # Vary the input as well as the execution ID. Runic does not specify activation order.
      input = signal(%{value: lost})
      {:ok, ref} = Durable.ref(instance, input.id)
      Repo.lose_reply(lost)
      result = Durable.start(instance, flow, input)
      assert :ets.lookup_element(Repo, :lost, 2) == lost
      assert execution_rows() == before + lost

      case lost do
        1 -> assert {:error, {:indeterminate, _}} = result
        26 -> assert {:ok, %{state: :completed, ref: ^ref}} = result
        _ -> assert {:error, {:persistence_failed, {:indeterminate, _}}} = result
      end

      {started, remaining} = Enum.split_while(visits, fn {_, _, writes} -> writes < lost end)
      for visit <- started, do: assert_received(^visit)
      refute_received {:visit, _, _}
      assert {:ok, %{state: :completed, ref: ^ref}} = Durable.resume(instance, ref)
      assert Durable.result(instance, ref) == {:ok, %{value: 55 + lost}}
      for visit <- remaining, do: assert_received(^visit)
      refute_received {:visit, _, _}
      assert execution_rows() == before + 26
    end
  end

  @tag obligation: "jido.durable.I6"
  test "a new owner replays an unsaved join without repeating the confirmed Action" do
    Process.register(self(), __MODULE__)
    instance = start_instance(:packed_pending_join, :packed)
    input = signal(%{step: 1})
    {:ok, ref} = Durable.ref(instance, input.id)
    owner = self()

    # Hold the second binding and its join just before the insert.
    Repo.intercept_insert(7, fn _insert ->
      send(owner, {:pending, self()})

      receive do
        :disconnect -> raise DBConnection.ConnectionError, message: "disconnected before insert"
      after
        5_000 -> raise "pending insert was not released"
      end
    end)

    {caller, monitor} = spawn_monitor(fn -> Durable.start(instance, RecoveryFlow, input) end)
    assert_receive {:action, 1, _}, 2_000
    assert_receive {:pending, worker}, 2_000
    assert execution_rows() == 6
    refute_received {:action, 2, _}
    Process.exit(caller, :kill)
    assert_receive {:DOWN, ^monitor, :process, ^caller, :killed}, 2_000
    send(worker, :disconnect)

    next = Task.async(fn -> Durable.resume(instance, ref) end)
    assert_receive {:action, 2, pid}, 2_000
    send(pid, :continue)
    assert {:ok, %{state: :completed}} = Task.await(next)
    refute_received {:action, _, _}
    assert {:ok, %{step: 2}} = Durable.result(instance, ref)
    assert execution_rows() == 10
  end

  @tag obligation: "jido.durable.I6"
  test "a large Action result can use a separate packed save without repeating any Action" do
    Process.register(self(), __MODULE__)
    instance = start_instance(:packed_large_result, :packed)

    # The large result fits one checkpoint but leaves too little space for the join events.
    [small, large] =
      for size <- [128, 1_039_000] do
        before = execution_rows()
        assert {:ok, %{state: :completed, ref: ref}} = Durable.start(instance, PayloadFlow, signal(%{size: size}))
        assert {:ok, %{value: ^size}} = Durable.result(instance, ref)
        assert_received {:visit, :produce}
        assert_received {:visit, :measure}
        assert_received {:visit, :finish}
        refute_received {:visit, _}
        execution_rows() - before
      end

    assert small == 12
    assert large == small + 1
  end

  @tag obligation: "jido.durable.I6"
  test "the size fallback rejects a replaced producer checkpoint" do
    Process.register(self(), __MODULE__)
    instance = start_instance(:packed_large_conflict, :packed)

    Repo.intercept_insert(6, fn insert ->
      result = insert.()
      replace_last_token()
      result
    end)

    assert {:error, {:persistence_failed, :conflict}} =
             Durable.start(instance, PayloadFlow, signal(%{size: 1_039_000}))

    assert execution_rows() == 6
    assert_received {:visit, :produce}
    refute_received {:visit, _}
  end

  @tag obligation: "jido.durable.I6"
  test "a lost reply during a split save stops before the next Action and resumes from either row" do
    Process.register(self(), __MODULE__)
    instance = start_instance(:packed_split_reply, :packed)

    for lost <- [7, 8] do
      before = execution_rows()
      input = signal(%{size: 1_039_000})
      {:ok, ref} = Durable.ref(instance, input.id)
      Repo.lose_reply(lost)

      assert {:error, {:persistence_failed, {:indeterminate, _}}} = Durable.start(instance, PayloadFlow, input)
      assert execution_rows() == before + lost
      assert_received {:visit, :produce}
      refute_received {:visit, _}

      assert {:ok, %{state: :completed}} = Durable.resume(instance, ref)
      assert {:ok, %{value: 1_039_000}} = Durable.result(instance, ref)
      assert execution_rows() == before + 13
      assert_received {:visit, :measure}
      assert_received {:visit, :finish}
      refute_received {:visit, _}
    end
  end

  @tag obligation: "jido.durable.I6"
  test "an oversized Action result stops execution before the next Action" do
    Process.register(self(), __MODULE__)
    instance = start_instance(:packed_oversized_result, :packed)
    input = signal(%{size: 1_048_576})
    {:ok, ref} = Durable.ref(instance, input.id)

    assert {:error, {:persistence_failed, {:rejected, :packed_checkpoint_too_large}}} =
             Durable.start(instance, PayloadFlow, input)

    assert_received {:visit, :produce}
    refute_received {:visit, _}
    assert {:ok, %{state: :ready}} = Durable.status(instance, ref)
  end

  @tag obligation: "jido.durable.I6"
  test "an oversized packed record is refused before writing it" do
    instance = start_instance(:packed_test_limit, :packed)
    input = signal(%{value: :binary.copy("x", 1_048_576)})

    assert {:error, {:rejected, :packed_checkpoint_too_large}} = Durable.start(instance, OneAction, input)
    assert execution_rows() == 0
  end

  defp chain(size, action) do
    Jido.Flow.new!(%{
      name: "packed_chain",
      components: chain_steps(size, action),
      output: Jido.Flow.Ref.result("s#{size}")
    })
  end

  defp branched_chain(size, sibling) do
    branch = %{
      kind: :step,
      name: "sibling",
      action: Visit,
      params: %{index: sibling, value: Jido.Flow.Ref.result("s1", :value)}
    }

    Jido.Flow.new!(%{
      name: "packed_branch",
      components: chain_steps(size, Visit) ++ [branch],
      output: %{chain: Jido.Flow.Ref.result("s#{size}", :value), sibling: Jido.Flow.Ref.result("sibling", :value)}
    })
  end

  defp chain_steps(size, action) do
    for i <- 1..size do
      value = if i == 1, do: Jido.Flow.Ref.input(:value), else: Jido.Flow.Ref.result("s#{i - 1}", :value)
      %{kind: :step, name: "s#{i}", action: action, params: %{index: i, value: value}}
    end
  end

  defp start_instance(name, layout) do
    persistence = [store: {EctoStore, repo: Repo}, direct_execution_layout: layout]
    start_supervised!({Jido, name: name, namespace: Atom.to_string(name), persistence: persistence}, id: name)
    name
  end

  defp signal(data), do: Jido.Signal.new!("packed.run", data, source: "/test/packed")

  defp first_two_keys do
    %{rows: [[first], [second]]} =
      Ecto.Adapters.SQL.query!(
        Repo,
        "SELECT key FROM jido_persistence_records WHERE CAST(key AS TEXT) LIKE 'jido:execution:v3:%' ORDER BY key LIMIT 2"
      )

    [first, second]
  end

  defp assert_replaced_predecessor_rejected(ordinal) do
    instance = start_instance(:packed_replaced, :packed)

    Repo.intercept_insert(ordinal, fn insert ->
      replace_last_token()
      insert.()
    end)

    assert {:error, {:persistence_failed, :conflict}} = Durable.start(instance, OneAction, signal(%{value: 1}))
    assert execution_rows() == ordinal - 1
  end

  defp replace_last_token do
    %{num_rows: 1} =
      Ecto.Adapters.SQL.query!(Repo, """
      UPDATE jido_persistence_records SET write_token = randomblob(16)
      WHERE key = (SELECT max(key) FROM jido_persistence_records WHERE CAST(key AS TEXT) LIKE 'jido:execution:v3:%')
      """)
  end

  defp execution_rows do
    %{rows: [[count]]} =
      Ecto.Adapters.SQL.query!(
        Repo,
        "SELECT count(*) FROM jido_persistence_records WHERE CAST(key AS TEXT) LIKE 'jido:execution:v3:%'"
      )

    count
  end

  defp write_count(queries), do: Map.get(queries, "INSERT", 0) + Map.get(queries, "UPDATE", 0)

  defp queries(work) do
    table = :ets.new(__MODULE__, [:public])
    handler = {__MODULE__, make_ref()}
    :ok = :telemetry.attach(handler, Repo.config()[:telemetry_prefix] ++ [:query], &__MODULE__.count_query/4, table)

    try do
      {work.(), Map.new(:ets.tab2list(table))}
    after
      :telemetry.detach(handler)
      :ets.delete(table)
    end
  end

  def count_query(_event, _measurements, %{query: query, result: result}, table) do
    [verb | _rest] = String.split(query, " ", parts: 2)
    :ets.update_counter(table, verb, 1, {verb, 0})

    if verb == "SELECT" and match?({:ok, %{num_rows: _}}, result) do
      {:ok, %{num_rows: rows}} = result
      :ets.update_counter(table, "rows", rows, {"rows", 0})
    end

    :ok
  end
end
