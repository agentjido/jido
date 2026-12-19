Code.require_file("../support/docker.exs", __DIR__)

defmodule Jido.Persistence.External.PostgresTest do
  use Jido.Test.Case, async: false

  @moduletag :service
  @moduletag timeout: 120_000
  @pool_size 4

  use Jido.Test.Persistence.Contracts.Store

  alias Jido.Persistence
  alias Jido.Persistence.ContinuationStore.Native
  alias Jido.Persistence.Ecto, as: EctoStore
  alias Jido.Test.AgentServer.RuntimeFixtures.RuntimeAgent

  defmodule Repo do
    use Ecto.Repo, otp_app: :jido, adapter: Ecto.Adapters.Postgres
  end

  defmodule CustomRecord do
    use Ecto.Schema

    @primary_key {:key, :binary, autogenerate: false, source: :id}
    schema "custom_records" do
      field(:value, :binary, source: :payload)
      field(:write_token, :binary, source: :version)
    end
  end

  defmodule TenantRecord do
    use Ecto.Schema

    @schema_prefix "agent_test"
    @primary_key {:key, :binary, autogenerate: false}
    schema "tenant_records" do
      field(:value, :binary)
      field(:write_token, :binary)
    end
  end

  defmodule TenantMigration do
    use Ecto.Migration

    def up, do: Jido.Persistence.Ecto.Migration.up(version: 3, prefix: "agent_test", table: :tenant_records)
    def down, do: Jido.Persistence.Ecto.Migration.down(version: 3, prefix: "agent_test", table: :tenant_records)
  end

  defmodule LongRecord do
    use Ecto.Schema
    @primary_key {:key, :binary, autogenerate: false}
    schema "long_application_namespace_for_active_persistence_records" do
      field(:value, :binary)
      field(:write_token, :binary)
    end
  end

  defmodule LongMigration do
    use Ecto.Migration

    @opts [version: 3, table: :long_application_namespace_for_active_persistence_records]
    def up, do: EctoStore.Migration.up(@opts)
    def down, do: EctoStore.Migration.down(@opts)
  end

  defmodule Increment do
    use Jido.Action, name: "postgres_increment"

    @impl true
    def run(%{value: value}, _context), do: {:ok, %{value: value + 1}}
  end

  defmodule ExampleFlow do
    use Jido.Flow, name: "postgres_delete_flow"

    flow do
      step "increment", action: Increment, params: %{value: input(:value)}
      output result("increment")
    end
  end

  for layout <- [:separate, :packed] do
    test "a separate job deletes all #{layout} standalone execution rows", %{store: store} do
      persistence = [store: store, direct_execution_layout: unquote(layout)]
      name = :postgres_delete_test
      start_supervised!({Jido, name: name, namespace: "postgres-delete", persistence: persistence}, id: name)
      before_count = Repo.aggregate(Jido.Persistence.Ecto.Record, :count)
      assert {:ok, %{ref: ref}} = Jido.Durable.start(name, ExampleFlow, signal("run", %{value: 1}))
      assert {:ok, %{value: 2}} = Jido.Durable.result(name, ref)
      assert Repo.aggregate(Jido.Persistence.Ecto.Record, :count) > before_count
      assert :ok = Task.await(Task.async(fn -> Jido.Durable.delete(name, ref) end))
      assert {:error, :not_found} = Jido.Durable.delete(name, ref)
      assert Repo.aggregate(Jido.Persistence.Ecto.Record, :count) == before_count
    end
  end

  test "native append and delete serialize on the exact execution generation", %{store: store} do
    {:ok, profile} = Persistence.Config.open(store: store, execution_layout: :native)
    {:ok, workflow} = Jido.Exec.compile(ExampleFlow, [])
    events = Runic.Workflow.build_log(workflow)

    for operation <- [:append, :delete, :compete] do
      id = {:jido_execution, "race", :durable, :flow, to_string(operation)}
      {:ok, scope} = Native.insert(profile, id, %{id: "race"})
      append = fn -> Native.append(scope, events, [], :host) end
      delete = fn -> Native.delete(scope) end

      case operation do
        :append ->
          assert [{:ok, _}, {:error, :conflict}] = race("UPDATE", append, delete, "jido_executions")

        :compete ->
          assert [{:ok, _}, {:error, :conflict}] = race("UPDATE", append, append, "jido_executions")

        :delete ->
          assert [:ok, {:error, :conflict}] = race("DELETE", delete, append, "jido_executions")
      end

      run = scope.cursor.run_id
      expected = if operation == :delete, do: 0, else: 1
      assert [[^expected]] = Repo.query!("SELECT count(*) FROM jido_execution_checkpoints WHERE run_id=$1", [run]).rows
    end
  end

  test "the Agent table follows the custom record schema and exposes JSON state", %{store: public} do
    Repo.query!("CREATE SCHEMA agent_test")
    assert :ok = Ecto.Migrator.up(Repo, 2_026_090_902, TenantMigration, log: false)
    tenant = {EctoStore, repo: Repo, schema: TenantRecord}
    agent = RuntimeAgent.instantiate!(id: "ticker", state: %{events: [], ticks: 7})
    scope = [namespace: "postgres-agent"]

    assert :ok = Persistence.create_agent(tenant, agent, scope)
    assert {:ok, ^agent} = Persistence.load_agent(tenant, RuntimeAgent, agent.id, scope)
    assert {:error, :not_found} = Persistence.load_agent(public, RuntimeAgent, agent.id, scope)

    sql = "SELECT state->>'ticks' FROM agent_test.tenant_records_agents WHERE agent_id = $1"
    assert %{rows: [["7"]]} = Repo.query!(sql, [agent.id])

    assert :ok = Persistence.delete_agent(tenant, RuntimeAgent, agent.id, scope)
    assert {:error, :deleted} = Persistence.load_agent(tenant, RuntimeAgent, agent.id, scope)
    assert_native_tenant(tenant, "tenant_records", "agent_test.")
    assert :ok = Ecto.Migrator.down(Repo, 2_026_090_902, TenantMigration, log: false)
  end

  test "a long byte table name leaves distinct identifiers for Agent storage and its index" do
    assert :ok = Ecto.Migrator.up(Repo, 2_026_090_903, LongMigration, log: false)
    store = {EctoStore, repo: Repo, schema: LongRecord}
    agent = RuntimeAgent.instantiate!(id: "long-source")
    assert :ok = Persistence.create_agent(store, agent, namespace: "long")
    assert {:ok, ^agent} = Persistence.load_agent(store, RuntimeAgent, agent.id, namespace: "long")
    assert_native_tenant(store, LongRecord.__schema__(:source), "")
    assert :ok = Ecto.Migrator.down(Repo, 2_026_090_903, LongMigration, log: false)
  end

  defp assert_native_tenant(store, source, prefix) do
    name = :native_tenant
    persistence = [store: store, execution_layout: :native]
    start_supervised!({Jido, name: name, namespace: "native-tenant", persistence: persistence}, id: name)
    assert {:ok, %{ref: ref}} = Jido.Durable.start(name, ExampleFlow, signal("run", %{value: 10}))
    assert {:ok, %{value: 11}} = Jido.Durable.result(name, ref)
    names = EctoStore.Execution.tables(source, Repo.__adapter__())
    sql = "SELECT status, result->>'value' FROM #{prefix}#{names.executions} WHERE execution_id=$1"
    assert [["completed", "11"]] = Repo.query!(sql, [ref.id]).rows
    assert :ok = Jido.Durable.delete(name, ref)
    assert [[0]] = Repo.query!("SELECT count(*) FROM #{prefix}#{names.facts}").rows
    stop_supervised!(name)
  end

  test "when two writers read revision zero only one can commit", %{store: store} do
    agent = RuntimeAgent.instantiate!(id: "race")
    scope = [namespace: "postgres-agent-race"]
    assert :ok = Persistence.create_agent(store, agent, scope)

    save = fn ticks ->
      change = %{agent | state: %{agent.state | ticks: ticks}}
      Persistence.save_agent(store, change, scope ++ [revision: 1, expected_revision: 0])
    end

    assert [:ok, {:error, :conflict}] = race("UPDATE", fn -> save.(1) end, fn -> save.(2) end, "jido_agents")
    assert {:ok, %{state: %{ticks: 1}}, 1} = Persistence.load_agent_with_revision(store, RuntimeAgent, agent.id, scope)
  end

  test "the packed insert checks and writes the configured table in the same schema" do
    Repo.query!("CREATE SCHEMA packed_test")

    Repo.query!(
      "CREATE TABLE packed_test.custom_records (id bytea PRIMARY KEY, payload bytea NOT NULL, version bytea NOT NULL)"
    )

    opts = [repo: Repo, schema: CustomRecord, repo_options: [prefix: "packed_test"]]
    persistence = [store: {Jido.Persistence.Ecto, opts}, direct_execution_layout: :packed]
    name = :postgres_packed_prefix
    start_supervised!({Jido, name: name, namespace: "postgres-prefix", persistence: persistence}, id: name)

    assert {:ok, %{state: :completed, ref: ref}} = Jido.Durable.start(name, ExampleFlow, signal("run", %{value: 1}))
    assert {:ok, %{value: 2}} = Jido.Durable.result(name, ref)
    assert :ok = Jido.Durable.delete(name, ref)
  end

  test "only one concurrent claim can create the first packed row" do
    key = "claim:#{unique_id()}"
    opts = [repo: Repo]
    on_exit(fn -> EctoStore.delete_checkpoints(key, opts) end)

    claim = fn n -> EctoStore.claim_execution(key, <<n>>, <<n::128>>, key <> ":index", opts) end

    winner =
      case race("INSERT", fn -> claim.(1) end, fn -> claim.(2) end) do
        [:ok, {:error, :conflict}] -> 1
        [{:error, :conflict}, :ok] -> 2
      end

    assert {:ok, [{^key, <<^winner>>, <<^winner::128>>}]} =
             EctoStore.read_range(key, key <> <<1>>, opts, :checkpoints)
  end

  test "a packed claim and delete reject an outer transaction" do
    key = "transaction:#{unique_id()}"
    opts = [repo: Repo]
    on_exit(fn -> EctoStore.delete_checkpoints(key, opts) end)
    rejected = {:error, {:rejected, :ecto_outer_transaction}}
    claim = fn -> EctoStore.claim_execution(key, "row", <<1::128>>, key <> ":index", opts) end
    assert {:ok, ^rejected} = Repo.transaction(claim)
    assert {:error, :not_found} = EctoStore.get(key, opts)
    assert :ok = claim.()
    assert {:ok, ^rejected} = Repo.transaction(fn -> EctoStore.delete_checkpoints(key, opts, <<1::128>>) end)
    assert {:ok, "row"} = EctoStore.get(key, opts)
  end

  describe "packed checkpoint races" do
    setup do
      head = "checkpoint-race:#{unique_id()}"
      previous = head <> <<0, 1::64>>
      next = head <> <<0, 2::64>>
      limit = head <> <<1>>
      opts = [repo: Repo]
      on_exit(fn -> EctoStore.delete_checkpoints(head, opts) end)

      assert :ok = EctoStore.compare_and_swap(head, :not_found, "head", opts)
      assert {:ok, [{^head, _, token}]} = EctoStore.read_range(head, limit, opts, :checkpoints)
      assert :ok = EctoStore.append_checkpoint(previous, "first", <<1::128>>, {head, token, limit}, opts)

      append = fn n ->
        EctoStore.append_checkpoint(next, <<n>>, <<n::128>>, {previous, <<1::128>>, limit}, opts)
      end

      {:ok, head: head, next: next, append: append, delete: fn -> EctoStore.delete_checkpoints(head, opts) end}
    end

    test "only one writer can append at the same position", %{append: append, next: next} do
      winner =
        case race("INSERT", fn -> append.(2) end, fn -> append.(3) end) do
          [:ok, {:error, :conflict}] -> 2
          [{:error, :conflict}, :ok] -> 3
        end

      assert {:ok, [{^next, <<^winner>>, <<^winner::128>>}]} =
               EctoStore.read_range(next, next <> <<1>>, [repo: Repo], :checkpoints)
    end

    test "delete rejects an append that checked the previous row before delete committed", c do
      assert [:ok, {:error, :conflict}] = race("DELETE", c.delete, fn -> c.append.(2) end)
      assert_empty_and_reusable(c.head)
    end

    test "delete includes an append that commits while delete waits", c do
      assert [:ok, :ok] = race("INSERT", fn -> c.append.(2) end, c.delete)
      assert_empty_and_reusable(c.head)
    end

    test "a stale delete cannot remove an execution that reused the ID", %{head: head, delete: delete} do
      opts = [repo: Repo]
      assert {:ok, [{^head, _, old} | _]} = EctoStore.read_range(head, head <> <<1>>, opts, :checkpoints)
      assert :ok = delete.()
      assert :ok = EctoStore.compare_and_swap(head, :not_found, "new", opts)
      assert {:error, :conflict} = EctoStore.delete_checkpoints(head, opts, old)
      assert {:ok, "new"} = EctoStore.get(head, opts)
    end
  end

  defp assert_empty_and_reusable(head) do
    assert {:ok, []} = EctoStore.read_range(head, head <> <<1>>, repo: Repo)
    assert :ok = EctoStore.compare_and_swap(head, :not_found, "new", repo: Repo)
  end

  # Stop the first statement at its row trigger. Release it only after the other
  # connection has reached the lock or finished without waiting.
  defp race(event, first, second, table \\ "jido_persistence_records") do
    Repo.query!("""
    CREATE FUNCTION pause_checkpoint() RETURNS trigger AS $$
    BEGIN
      PERFORM pg_advisory_xact_lock(851756);
      RETURN #{if event == "DELETE", do: "OLD", else: "NEW"};
    END;
    $$ LANGUAGE plpgsql
    """)

    Repo.query!("""
    CREATE TRIGGER pause_checkpoint BEFORE #{event} ON #{table}
    FOR EACH ROW EXECUTE FUNCTION pause_checkpoint()
    """)

    {a, first_backend} = writer(first)
    {b, second_backend} = writer(second)
    refute first_backend == second_backend

    {:ok, true} =
      Repo.transaction(
        fn ->
          Repo.query!("SELECT pg_advisory_xact_lock(851756)")
          send(a.pid, :start)
          eventually(fn -> blocked?(first_backend) end, timeout: 10_000)
          send(b.pid, :start)
          eventually(fn -> blocked?(second_backend) or not Process.alive?(b.pid) end, timeout: 10_000)
        end,
        timeout: 30_000
      )

    Task.await_many([a, b], 10_000)
  after
    Repo.query!("DROP TRIGGER IF EXISTS pause_checkpoint ON #{table}")
    Repo.query!("DROP FUNCTION IF EXISTS pause_checkpoint()")
  end

  # Reserve both connections before holding the trigger lock. Observe the
  # actual backend of each writer, independent of the other pool connections.
  defp writer(operation) do
    parent = self()

    task =
      Task.async(fn ->
        Repo.checkout(fn -> run_writer(parent, operation) end, timeout: 45_000)
      end)

    pid = task.pid
    assert_receive {:connected, ^pid, backend}, 10_000
    {task, backend}
  end

  defp run_writer(parent, operation) do
    %{rows: [[backend]]} = Repo.query!("SELECT pg_backend_pid()")
    send(parent, {:connected, self(), backend})

    receive do
      :start -> operation.()
    after
      30_000 -> flunk("writer was never released")
    end
  end

  defp blocked?(backend) do
    %{rows: [[blocked]]} = Repo.query!("SELECT cardinality(pg_blocking_pids($1)) > 0", [backend])
    blocked
  end

  setup_all do
    container =
      Jido.Test.External.Docker.start!(
        "postgres:17-alpine",
        5432,
        [
          env: [
            POSTGRES_PASSWORD: "jido-system-only",
            POSTGRES_DB: "jido_system"
          ]
        ],
        &on_exit/1
      )

    start_supervised!(
      {Repo,
       hostname: "127.0.0.1",
       port: container.port,
       username: "postgres",
       password: "jido-system-only",
       database: "jido_system",
       pool_size: @pool_size,
       log: false}
    )

    # The race tests need two writers and an independent lock holder.
    # One successful query can precede authentication of the other connections.
    %{pid: pool} = Ecto.Adapter.lookup_meta(Repo)

    eventually(
      fn -> match?([%{ready_conn_count: @pool_size}], DBConnection.get_connection_metrics(pool)) end,
      timeout: 30_000
    )

    Ecto.Migrator.up(Repo, 2_026_090_901, Jido.Persistence.Ecto.Migration, log: false)
    {:ok, store: {Jido.Persistence.Ecto, repo: Repo}}
  end
end
