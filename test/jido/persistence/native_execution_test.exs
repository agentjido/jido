defmodule Jido.Persistence.NativeExecutionTest do
  use Covenant.Case, component: "jido.persistence.execution_backend", async: false

  alias Jido.{Durable, Signal}
  alias Jido.Instance.Mesh
  alias Jido.Persistence.{Config, ContinuationStore, NamespaceManifest}
  alias Jido.Persistence.ContinuationStore.Native
  alias Jido.Persistence.Ecto, as: SQL
  alias Jido.Test.Persistence.{EctoRepo, EctoSupport}

  defmodule LostReply do
    defdelegate __adapter__(), to: EctoRepo
    defdelegate in_transaction?(), to: EctoRepo
    defdelegate query!(sql, params, opts), to: EctoRepo
    defdelegate get(schema, key, opts), to: EctoRepo
    defdelegate one(query, opts), to: EctoRepo
    defdelegate all(query, opts), to: EctoRepo
    defdelegate insert_all(schema, rows, opts), to: EctoRepo
    defdelegate update_all(query, fields, opts), to: EctoRepo
    defdelegate delete_all(query, opts), to: EctoRepo

    def transact(work, opts) do
      {:ok, :saved} = EctoRepo.transact(work, opts)
      raise DBConnection.ConnectionError, message: "lost transaction reply"
    end
  end

  defmodule Invoice do
    use Jido.Flow, name: "native_execution_invoice"

    flow do
      step "double", amount <- input(:amount) do
        {:ok, %{amount: amount * 2}}
      end

      output result("double")
    end
  end

  defmodule Failure do
    use Jido.Action, name: "native_failure"
    @impl true
    def run(_, _), do: {:error, :expected_failure}
  end

  defmodule Decline do
    use Jido.Flow, name: "native_decline"

    flow do
      step "decline", action: Failure, params: %{}
      output result("decline")
    end
  end

  defmodule Payload do
    use Jido.Flow, name: "native_payload"

    flow do
      step "payload", value <- input(:value) do
        {:ok, %{value: value}}
      end

      output result("payload")
    end
  end

  defmodule Approval do
    use Jido.Flow, name: "native_execution_approval"

    flow do
      selection "decision" do
        await "approved", event: "invoice.approved", match: %{id: input(:id)}
        timer "expired", after_ms: 10_000
      end

      output result("decision")
    end
  end

  defmodule Review do
    use Jido.Flow, name: "native_execution_review"

    flow do
      await "sign", event: "invoice.signed", match: %{id: input(:id)}
      output %{reviewer: result("sign", :reviewer)}
    end
  end

  defmodule Reviewer do
    use Jido.Agent, name: "native_execution_reviewer"

    state do
      schema Jido.Joi.object(%{reviewer: Jido.Joi.string() |> Jido.Joi.default("")})
    end

    routes do
      route "invoice.review", Review
    end
  end

  defmodule Upgrade do
    use Ecto.Migration
    def up, do: SQL.Migration.up(from: 2, version: 3)
    def down, do: SQL.Migration.down(from: 2, version: 3)
  end

  setup context do
    path = EctoSupport.database_path(:native_execution)
    options = Keyword.put(EctoSupport.repo_start_options(path), :foreign_keys, Map.get(context, :foreign_keys, :on))
    start_supervised!({EctoRepo, options})
    EctoSupport.migrate!()
    on_exit(fn -> EctoSupport.remove_database(path) end)
    %{store: {SQL, repo: EctoRepo}}
  end

  @tag obligation: "jido.persistence.execution_backend.I1"
  test "native execution storage is opt-in and cannot reinterpret a binary namespace", %{store: store} do
    assert {:ok, profile} = Config.open(store: store, execution_layout: :native)
    assert {:ok, binary} = Config.open(store)
    assert {:error, _} = Config.open(store: Jido.Persistence.ETS, execution_layout: :native)
    assert {:error, _} = Config.open(store: store, execution_layout: :native, direct_execution_layout: :packed)
    assert :ok = NamespaceManifest.open(binary, "existing")
    assert {:error, {:persistence_namespace_mismatch, _, _}} = NamespaceManifest.open(profile, "existing")
    assert {:error, _} = NamespaceManifest.open(profile, "fresh")
    assert {:error, :not_found} = NamespaceManifest.read(profile, "fresh")
    migrate()
    assert :ok = NamespaceManifest.open(profile, "fresh")
    assert {:error, {:persistence_namespace_mismatch, _, _}} = NamespaceManifest.open(binary, "fresh")
  end

  @tag obligation: "jido.persistence.execution_backend.I1", foreign_keys: :off
  test "native storage requires the running SQLite connections to enforce foreign keys", %{store: store} do
    migrate()
    assert [[0]] = EctoRepo.query!("PRAGMA foreign_keys").rows
    assert {:ok, profile} = Config.open(store: store, execution_layout: :native)
    assert {:error, :execution_foreign_keys_required} = NamespaceManifest.open(profile, "disabled")
    assert {:error, :not_found} = NamespaceManifest.read(profile, "disabled")
  end

  @tag obligation: "jido.persistence.execution_backend.I1"
  test "migration three adds and removes only the execution tables" do
    before = tables()
    assert :ok = Ecto.Migrator.up(EctoRepo, 2_026_090_902, Upgrade, log: false)

    assert tables() -- before ==
             ~w(jido_execution_checkpoints jido_execution_facts jido_execution_tool_receipts jido_execution_waits jido_executions)

    assert :ok = Ecto.Migrator.down(EctoRepo, 2_026_090_902, Upgrade, log: false)
    assert tables() == before
  end

  @tag obligation: "jido.persistence.execution_backend.I1"
  test "SQL rows supply the saved result without any binary execution records", %{store: store} do
    migrate()

    for codec <- [Jido.Persistence.Codec.Term, Jido.Persistence.Codec.JSON] do
      instance = start_native(store, codec, "invoices/#{codec}")
      signal = Signal.new!("invoice.submit", %{amount: 7}, source: "/test")
      assert {:ok, %{state: :completed, ref: ref}} = Durable.start(instance, Invoice, signal)
      assert {:ok, %{amount: 14}} = Durable.result(instance, ref)
      assert {:ok, %{state: :completed}} = Durable.start(instance, Invoice, signal)
      assert {:error, :execution_input_changed} = Durable.start(instance, Invoice, %{signal | data: %{amount: 8}})

      [[run_id, "completed", count, 14]] =
        EctoRepo.query!(
          "SELECT run_id, status, revision, json_extract(result, '$.amount') FROM jido_executions WHERE namespace=?",
          [ref.namespace]
        ).rows

      assert count > 0

      assert [[^count]] =
               EctoRepo.query!("SELECT COUNT(*) FROM jido_execution_checkpoints WHERE run_id=?", [blob(run_id)]).rows

      assert [[14]] =
               EctoRepo.query!(
                 "SELECT json_extract(value, '$.value.amount') FROM jido_execution_facts WHERE run_id=? AND step_name='double'",
                 [blob(run_id)]
               ).rows

      assert [[0]] =
               EctoRepo.query!(
                 "SELECT count(*) FROM jido_persistence_records WHERE CAST(key AS TEXT) LIKE 'jido:execution:%'"
               ).rows

      assert :ok = Durable.delete(instance, ref)
      assert {:error, :not_found} = Durable.status(instance, ref)

      for table <- ~w(jido_executions jido_execution_checkpoints jido_execution_facts) do
        assert [[0]] = EctoRepo.query!("SELECT COUNT(*) FROM " <> table).rows
      end

      stop_supervised!(instance)
    end
  end

  @tag obligation: "jido.persistence.execution_backend.I3"
  test "terminal errors remain failed across a restart and allow cleanup", %{store: store} do
    migrate()
    i = start_native(store, Jido.Persistence.Codec.Term, "decline")
    signal = Signal.new!("invoice.submit", %{amount: 7}, source: "/test")
    assert {:ok, %{state: :failed, ref: ref}} = Durable.start(i, Decline, signal)
    assert {:error, _} = failure = Durable.result(i, ref)

    assert [["failed", 1, 1]] =
             EctoRepo.query!("SELECT status, error IS NOT NULL, completed_at IS NOT NULL FROM jido_executions").rows

    stop_supervised!(i)
    ^i = start_native(store, Jido.Persistence.Codec.Term, "decline")
    assert {:ok, %{state: :failed}} = Durable.resume(i, ref)
    assert ^failure = Durable.result(i, ref)
    assert :ok = Durable.delete(i, ref)
  end

  @tag obligation: "jido.persistence.execution_backend.I3"
  test "a fact can span the packed limit and preserve non-JSON values", %{store: store} do
    migrate()
    i = start_native(store, Jido.Persistence.Codec.Term, "large")
    value = %{data: :binary.copy("z", 1_048_577), bytes: <<255, 0>>, typed: {:ok, -0.0}, both: %{"id" => 1, id: 2}}
    signal = Signal.new!("invoice.submit", %{value: value}, source: "/test")
    assert {:ok, %{state: :completed, ref: ref}} = Durable.start(i, Payload, signal)
    assert {:ok, %{value: ^value}} = Durable.result(i, ref)
    assert {:error, :execution_definition_changed} = Durable.start(i, Invoice, signal)
    assert :ok = Durable.delete(i, ref)
  end

  @tag obligation: "jido.persistence.execution_backend.I2"
  test "native writes reject a surrounding SQL transaction", %{store: store} do
    migrate()
    {:ok, profile} = Config.open(store: store, execution_layout: :native)
    id = {:jido_execution, "tx", :durable, :flow, "1"}

    assert {:error, {:rejected, :ecto_outer_transaction}} =
             EctoRepo.transact(fn -> Native.insert(profile, id, %{id: "1"}) end)

    assert {:error, :not_found} = Native.open(profile, id, :read)
  end

  @tag obligation: "jido.persistence.execution_backend.I3"
  test "a restart restores a timed wait and accepts a Signal exactly once", %{store: store} do
    migrate()
    ns = "timed"
    i = start_native(store, Jido.Persistence.Codec.Term, ns)
    input = Signal.new!("invoice.start", %{id: 7}, source: "/test")

    assert {:ok, %{state: :waiting, ref: ref, waits: [%{id: wait}], next_wake_at: 11_000}} =
             Durable.start(i, Approval, input, now: 1_000)

    assert [["waiting", 11_000]] = EctoRepo.query!("SELECT status, next_wake_at FROM jido_executions").rows
    assert {:error, :not_finished} = Durable.delete(i, ref)
    stop_supervised!(i)
    ^i = start_native(store, Jido.Persistence.Codec.Term, ns)
    assert {:ok, %{state: :waiting, waits: [%{id: ^wait}]}} = Durable.resume(i, ref, now: 1_001)
    signal = Signal.new!("invoice.approved", %{id: 7}, source: "/test")
    assert {:ok, %{state: :completed}} = Durable.signal(i, ref, wait, signal, now: 1_005)
    assert {:ok, %{state: :completed}} = Durable.signal(i, ref, wait, signal, now: 1_007)

    assert {:error, %{details: %{reason: :conflicting_input_id}}} =
             Durable.signal(i, ref, wait, %{signal | data: %{id: 2}}, now: 1_008)

    assert [["request", nil], ["input", 1_005], ["resolution", 1_005]] =
             EctoRepo.query!("SELECT kind, accepted_at FROM jido_execution_waits ORDER BY revision").rows

    assert :ok = Durable.delete(i, ref)
    assert [[0]] = EctoRepo.query!("SELECT count(*) FROM jido_execution_waits").rows
  end

  @tag obligation: "jido.persistence.execution_backend.I3"
  test "a timer resumes across both Term compression settings and stored identity dictionaries", %{store: store} do
    migrate()
    codec = Jido.Persistence.Codec.Term
    i = start_native(store, codec, "timer")
    signal = Signal.new!("invoice.start", %{id: 2}, source: "/test")
    assert {:ok, %{state: :waiting, ref: ref}} = Durable.start(i, Approval, signal, now: 1_000)
    rows = EctoRepo.query!("SELECT events FROM jido_execution_checkpoints").rows

    assert Enum.any?(rows, fn [bytes] ->
             match?({:ok, {:jido_execution_dictionary, 1, _, _}}, codec.decode(bytes, trusted: true))
           end)

    stop_supervised!(i)
    ^i = start_native(store, codec, "timer", true)
    assert {:ok, %{state: :completed, waits: []}} = Durable.resume(i, ref, now: 11_000)
    assert {:ok, result} = Durable.result(i, ref)
    stop_supervised!(i)
    ^i = start_native(store, codec, "timer")
    assert {:ok, ^result} = Durable.result(i, ref)
    assert :ok = Durable.delete(i, ref)
  end

  @tag obligation: "jido.persistence.execution_backend.I3"
  test "Agent Turns retain their checkpoint until terminal Agent commit and survive restart", %{store: store} do
    migrate()
    ns = "agents"
    i = start_native(store, Jido.Persistence.Codec.Term, ns)
    address = Jido.Agent.Address.new!(namespace: ns, partition: "north", id: "101")
    assert {:ok, ^address} = Jido.create_agent(i, address, Reviewer)
    assert {:ok, pid} = Jido.activate_agent(i, address)
    assert :ok = Jido.AgentServer.await_ready(pid)
    input = Signal.new!("invoice.review", %{id: 7}, source: "/test")
    assert {:ok, %{status: :waiting, turn_id: turn}} = Jido.call(i, address, input)

    assert [["turn", "north", "101", ^turn, "waiting"]] =
             EctoRepo.query!("SELECT execution_kind, partition, agent_id, execution_id, status FROM jido_executions").rows

    stop_supervised!(i)
    ^i = start_native(store, Jido.Persistence.Codec.Term, ns)
    assert {:ok, pid} = Jido.activate_agent(i, address)
    assert :ok = Jido.AgentServer.await_ready(pid)
    approved = Signal.new!("invoice.signed", %{id: 7, reviewer: "Emma"}, source: "/test")
    assert {:ok, %{status: :committed, turn_id: ^turn} = done} = Jido.call(i, address, approved)
    assert %{reviewer: "Emma"} = Jido.AgentServer.snapshot(pid).agent.state

    assert Jido.Test.Eventually.eventually(fn ->
             EctoRepo.query!("SELECT count(*) FROM jido_executions").rows == [[0]]
           end)

    assert {:ok, ^done} = Jido.call(i, address, approved)
  end

  @tag obligation: "jido.persistence.execution_backend.I1"
  test "Mesh keeps execution storage at the authority and limits peers to their Agents", %{store: store} do
    migrate()
    address = Jido.Agent.Address.new!(namespace: "mesh", partition: "eu", id: "reviewer")
    profile = [store: store, execution_layout: :native]
    opts = [instance: __MODULE__.Peer, members: [node()], addresses: [address], store: profile]
    mesh = start_supervised!({Mesh, opts})
    peer = Mesh.options(mesh)[:persistence]
    assert {:ok, %{execution_layout: :native} = config} = Config.open(peer)
    assert :ok = NamespaceManifest.open(config, address.namespace)
    id = {:jido_execution, "mesh", "eu", "reviewer", "turn"}
    other = put_elem(id, 3, "foreign")
    assert {:error, :cluster_not_home} = Native.open(config, other, :read)
    assert {:ok, scope} = Native.insert(config, id, %{id: "turn"})
    assert {:ok, %{metadata: %{id: "turn"}}} = Native.open(config, id, :read)
    assert [["reviewer", "turn"]] = EctoRepo.query!("SELECT agent_id, execution_id FROM jido_executions").rows
    {_, auth} = scope.config.store

    assert {:error, {:rejected, :cluster_not_home}} =
             Mesh.request(mesh, {:execution, id, auth[:epoch] + 1, :write, {:delete, scope.cursor}})

    assert {:error, :cluster_not_home} =
             Mesh.request(mesh, {:execution, id, auth[:epoch], :read, {:snapshot, <<0::128>>, 1}})

    assert {:error, {:rejected, :cluster_not_home}} =
             Mesh.request(mesh, {:execution, id, nil, :write, {:insert, :malformed}})

    assert :ok = Native.delete(scope)

    start_supervised!({Jido, Mesh.options(mesh)})
    assert {:ok, ^address} = Jido.create_agent(__MODULE__.Peer, address, Reviewer)
    assert {:ok, pid} = Jido.activate_agent(__MODULE__.Peer, address)
    assert :ok = Jido.AgentServer.await_ready(pid)
    input = Signal.new!("invoice.review", %{id: 7}, source: "/test")
    assert {:ok, %{status: :waiting, turn_id: turn}} = Jido.call(__MODULE__.Peer, address, input)

    assert [["reviewer", ^turn, "waiting"]] =
             EctoRepo.query!("SELECT agent_id, execution_id, status FROM jido_executions").rows

    signed = Signal.new!("invoice.signed", %{id: 7, reviewer: "Emma"}, source: "/test")
    assert {:ok, %{status: :committed, turn_id: ^turn}} = Jido.call(__MODULE__.Peer, address, signed)

    assert Jido.Test.Eventually.eventually(fn ->
             EctoRepo.query!("SELECT count(*) FROM jido_executions").rows == [[0]]
           end)
  end

  @tag obligation: "jido.persistence.execution_backend.I3"
  test "tool slots are independent and replay returns the saved result without another call", %{store: store} do
    migrate()
    i = start_native(store, Jido.Persistence.Codec.Term, "tools")
    signal = Signal.new!("invoice.submit", %{amount: 9}, source: "/test")
    {:ok, %{ref: ref}} = Durable.start(i, Invoice, signal)
    id = Durable.Ref.execution_id(ref)
    {:ok, config} = Jido.Persistence.resolve_config(:inherit, i)
    :ok = ContinuationStore.register(i, id, config)
    record = ContinuationStore.tool_recorder(i, id)

    tasks =
      for slot <- [1, 2] do
        Task.async(fn ->
          record.(slot, %{slot: slot}, fn -> {%{normalized: %{model_content: "result #{slot}"}}, []} end)
        end)
      end

    for {slot, task} <- Enum.zip(1..2, tasks) do
      assert {:ok, result} = Task.await(task)
      assert {:ok, ^result} = record.(slot, %{slot: slot}, fn -> flunk("called twice") end)
      assert {:error, :tool_call_changed_on_replay} = record.(slot, :changed, fn -> flunk("changed call") end)
    end

    assert [[2]] = EctoRepo.query!("SELECT count(*) FROM jido_execution_tool_receipts").rows
    assert :ok = ContinuationStore.release_registration(i, id)
    assert :ok = Durable.delete(i, ref)
    assert [[0]] = EctoRepo.query!("SELECT count(*) FROM jido_execution_tool_receipts").rows
  end

  @tag obligation: "jido.persistence.execution_backend.I3"
  test "worker replay loads pending lifecycle inputs and keeps completed values as references", %{store: store} do
    migrate()
    i = start_native(store, Jido.Persistence.Codec.Term, "frontier")
    signal = Signal.new!("invoice.submit", %{amount: 7}, source: "/test")
    {:ok, %{ref: ref}} = Durable.start(i, Invoice, signal)
    id = Durable.Ref.execution_id(ref)
    {:ok, config} = Jido.Persistence.resolve_config(:inherit, i)
    :ok = ContinuationStore.register(i, id, config)
    assert {:ok, recovery} = ContinuationStore.stream(id, {id, i})
    assert Enum.any?(recovery, &match?(%Runic.Workflow.RunnableCompleted{result_fact: %Runic.Workflow.FactRef{}}, &1))
    assert {:ok, full} = ContinuationStore.stream(id, i)
    refute Enum.any?(full, &match?(%Runic.Workflow.RunnableCompleted{result_fact: %Runic.Workflow.FactRef{}}, &1))
    assert Enum.any?(full, &match?(%Runic.Workflow.RunnableCompleted{result_fact: %Runic.Workflow.Fact{}}, &1))
    # An inactive intermediate is fetched for full inspection only.
    EctoRepo.query!("UPDATE jido_execution_facts SET value='{}' WHERE step_name='double'")
    assert {:ok, %{amount: 14}} = Durable.result(i, ref)
    assert {:error, :invalid_execution_checkpoint} = ContinuationStore.stream(id, i)
    assert :ok = ContinuationStore.release_registration(i, id)
  end

  @tag obligation: "jido.persistence.execution_backend.I3"
  test "missing or corrupt rows stop recovery without a fresh start", %{store: store} do
    migrate()
    i = start_native(store, Jido.Persistence.Codec.Term, "corruption")

    for operation <- [
          "DELETE FROM jido_execution_checkpoints WHERE revision=2",
          "DELETE FROM jido_execution_facts WHERE step_name='double'",
          "UPDATE jido_execution_facts SET value='{}'",
          "UPDATE jido_executions SET revision = 0",
          "UPDATE jido_executions SET revision = 1",
          "UPDATE jido_executions SET input='{}'"
        ] do
      signal = Signal.new!("invoice.submit", %{amount: 1}, source: "/test")
      {:ok, %{ref: ref}} = Durable.start(i, Invoice, signal)
      EctoRepo.query!(operation)
      assert {:error, :invalid_execution_checkpoint} = Durable.result(i, ref)
      assert {:error, :invalid_execution_checkpoint} = Durable.resume(i, ref)
      EctoRepo.query!("DELETE FROM jido_executions")
    end
  end

  @tag obligation: "jido.persistence.execution_backend.I2"
  test "an obsolete deletion cannot remove a different run with the same ID", %{store: store} do
    migrate()
    i = start_native(store, Jido.Persistence.Codec.Term, "generation")
    signal = Signal.new!("invoice.submit", %{amount: 2}, source: "/test")
    {:ok, %{ref: ref}} = Durable.start(i, Invoice, signal)
    {:ok, config} = Jido.Persistence.resolve_config(:inherit, i)
    {:ok, old} = Native.open(config, Durable.Ref.execution_id(ref), :read)
    :ok = Durable.delete(i, ref)
    {:ok, %{ref: ^ref}} = Durable.start(i, Invoice, %{signal | data: %{amount: 4}})
    assert {:error, :conflict} = Native.delete(old)
    assert {:error, :conflict} = ContinuationStore.collect_committed(i, old.id, old)
    assert {:ok, %{amount: 8}} = Durable.result(i, ref)
  end

  @tag obligation: "jido.persistence.execution_backend.I2"
  test "a stale worker cannot publish progress after a replacement registers", %{store: store} do
    migrate()
    i = start_native(store, Jido.Persistence.Codec.Term, "replacement")
    signal = Signal.new!("invoice.submit", %{amount: 7}, source: "/test")
    {:ok, %{ref: ref}} = Durable.start(i, Invoice, signal)
    id = Durable.Ref.execution_id(ref)
    {:ok, config} = Jido.Persistence.resolve_config(:inherit, i)
    :ok = ContinuationStore.register(i, id, config)
    {:ok, [event | _]} = ContinuationStore.stream(id, i)
    record = ContinuationStore.tool_recorder(i, id)
    assert :ok = ContinuationStore.release_registration(i, id)
    assert :ok = Durable.delete(i, ref)
    assert {:ok, %{ref: ^ref}} = Durable.start(i, Invoice, signal)
    :ok = ContinuationStore.register(i, id, config)
    assert {:error, :execution_owner_replaced} = record.(1, :old_call, fn -> flunk("stale tool ran") end)
    assert {:error, :execution_owner_replaced} = ContinuationStore.append(id, [event], {id, i})
    assert :ok = ContinuationStore.release_registration(i, id)
    assert {:ok, %{amount: 14}} = Durable.result(i, ref)
  end

  @tag obligation: "jido.persistence.execution_backend.I2"
  test "a scope prepares one run, rejects other metadata, and stops once its run is replaced", %{store: store} do
    migrate()
    i = start_native(store, Jido.Persistence.Codec.Term, "scope")
    {:ok, config} = Jido.Persistence.resolve_config(:inherit, i)
    id = {:jido_execution, "scope", :durable, :flow, "fresh"}

    assert {:ok, %Native{cursor: nil, access: :write} = empty} = Native.register(config, id)
    assert :ok = Native.collect(config, id)

    for guarded <- [Native.delete(empty), Native.read_fact(empty, {:jido_durable, 1, :execution}), Native.stream(empty)] do
      assert guarded == {:error, :invalid_execution_checkpoint}
    end

    assert {:ok, %Native{cursor: %{revision: 0}, metadata: %{n: 1}} = scope} = Native.prepare(empty, %{n: 1})
    assert {:ok, ^scope} = Native.prepare(scope, %{n: 1})
    assert {:error, :execution_prepare_conflict} = Native.prepare(scope, %{n: 2})
    assert {:ok, ^scope} = Native.append(scope, [], %{}, :host)
    assert {:error, :not_found} = Native.stream(scope)

    # A second writer that registered before the insert finds the run and keeps its metadata.
    assert {:ok, %Native{metadata: %{n: 1}}} = Native.prepare(empty, %{n: 1})
    assert {:error, :execution_prepare_conflict} = Native.prepare(empty, %{n: 2})

    compact = Native.compact(scope)
    assert {:ok, %{n: 1}} = Native.read_fact(compact, {:jido_durable, 1, :execution})
    assert {:ok, %Native{metadata: %{n: 1}}} = Native.prepare(compact, %{n: 1})

    assert :ok = Native.delete(scope)
    assert {:error, :not_found} = Native.open(config, id, :read)
    assert {:ok, %Native{cursor: %{run_id: replacement}}} = Native.insert(config, id, %{n: 1})
    refute replacement == scope.cursor.run_id

    assert {:error, :execution_owner_replaced} = Native.read_fact(compact, {:jido_durable, 1, :execution})
    assert {:error, :execution_owner_replaced} = Native.prepare(compact, %{n: 1})
    assert :ok = Native.collect(config, id)
    assert {:error, :not_found} = Native.open(config, id, :read)
  end

  @tag obligation: "jido.persistence.execution_backend.I2"
  test "a lost transaction reply verifies the original write and never appends a duplicate" do
    migrate()
    i = start_native({SQL, repo: LostReply}, Jido.Persistence.Codec.Term, "lost")
    signal = Signal.new!("invoice.submit", %{amount: 5}, source: "/test")
    assert {:ok, %{state: :completed, ref: ref}} = Durable.start(i, Invoice, signal)
    assert {:ok, %{amount: 10}} = Durable.result(i, ref)
    assert [[1]] = EctoRepo.query!("SELECT COUNT(*) FROM jido_execution_facts WHERE step_name='double'").rows
  end

  @tag obligation: "jido.persistence.execution_backend.I2"
  test "a rejected fact rolls back the whole batch, then recovery continues", %{store: store} do
    migrate()
    i = start_native(store, Jido.Persistence.Codec.Term, "reject")

    EctoRepo.query!("""
    CREATE TRIGGER block_result BEFORE INSERT ON jido_execution_facts
    WHEN NEW.step_name = 'double'
    BEGIN SELECT RAISE(ABORT, 'reject result'); END
    """)

    signal = Signal.new!("invoice.submit", %{amount: 6}, source: "/test")
    assert {:error, _} = Durable.start(i, Invoice, signal)
    [[n]] = EctoRepo.query!("SELECT revision FROM jido_executions").rows
    assert n > 0
    assert [[^n]] = EctoRepo.query!("SELECT COUNT(*) FROM jido_execution_checkpoints").rows
    assert [[0]] = EctoRepo.query!("SELECT COUNT(*) FROM jido_execution_facts WHERE step_name='double'").rows
    EctoRepo.query!("DROP TRIGGER block_result")
    {:ok, ref} = Durable.ref(i, signal.id)
    assert {:ok, %{state: :completed}} = Durable.resume(i, ref)
    assert {:ok, %{amount: 12}} = Durable.result(i, ref)
  end

  defp blob(bytes), do: {:blob, bytes}

  defp migrate, do: Ecto.Migrator.up(EctoRepo, 2_026_090_902, Upgrade, log: false)

  defp start_native(store, codec, namespace, compression \\ false) do
    name = __MODULE__.Instance
    config = [store: store, codec: codec, execution_layout: :native, execution_compression: compression]
    start_supervised!({Jido, name: name, namespace: namespace, persistence: config}, id: name)
    name
  end

  defp tables do
    EctoRepo.query!("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name").rows |> List.flatten()
  end
end
