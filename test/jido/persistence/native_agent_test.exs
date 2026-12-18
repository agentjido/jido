defmodule Jido.Persistence.NativeAgentTest do
  use Covenant.Case, component: "jido.persistence.agent_backend", async: false

  alias Jido.Agent.Address
  alias Jido.Instance.Mesh
  alias Jido.Persistence
  alias Jido.Persistence.{Codec, Config, Inspector, NamespaceManifest, Store}
  alias Jido.Persistence.Ecto, as: SQL
  alias Jido.Test.Agent.EvolutionFixtures
  alias Jido.Test.AgentServer.RuntimeFixtures.RuntimeAgent
  alias Jido.Test.Persistence.{EctoRepo, EctoSupport}

  defmodule CustomRecord do
    use Ecto.Schema
    @primary_key {:key, :binary, autogenerate: false}
    schema "jido" do
      field(:value, :binary)
      field(:write_token, :binary)
    end
  end

  defmodule CustomMigration do
    use Ecto.Migration
    def up, do: SQL.Migration.up(version: 2, table: :jido)
    def down, do: SQL.Migration.down(version: 2, table: :jido)
  end

  setup_all do
    path = EctoSupport.database_path(:native_agent)
    start_supervised!({EctoRepo, EctoSupport.repo_start_options(path)})
    EctoSupport.migrate!()
    on_exit(fn -> EctoSupport.remove_database(path) end)
    %{store: {SQL, repo: EctoRepo}}
  end

  @tag obligation: "jido.persistence.agent_backend.I2"
  test "a custom byte table called jido cannot read or delete the default Agent", %{store: store} do
    sibling = {SQL, repo: EctoRepo, schema: CustomRecord}
    opts = [namespace: "same"]
    agent = RuntimeAgent.instantiate!(id: "same")

    assert :ok = Persistence.create_agent(store, agent, opts)
    assert :ok = Ecto.Migrator.up(EctoRepo, 3, CustomMigration, log: false)
    assert {:error, :not_found} = Persistence.load_agent(sibling, RuntimeAgent, agent.id, opts)
    assert :ok = Persistence.create_agent(sibling, agent, opts)
    assert :ok = Persistence.delete_agent(sibling, RuntimeAgent, agent.id, opts)
    assert {:error, :deleted} = Persistence.load_agent(sibling, RuntimeAgent, agent.id, opts)
    assert :ok = Ecto.Migrator.down(EctoRepo, 3, CustomMigration, log: false)
    assert {:ok, ^agent} = Persistence.load_agent(store, RuntimeAgent, agent.id, opts)
  end

  @tag obligation: "jido.persistence.agent_backend.I2"
  test "an old tombstone without a manifest cannot be replaced by an SQL Agent", %{store: store} do
    address = Address.new!(namespace: "pre-manifest", id: "removed")
    opts = [namespace: address.namespace]
    key = Persistence.agent_key(address)
    agent = RuntimeAgent.instantiate!(id: address.id)
    {:ok, tombstone} = Persistence.Record.build_tombstone(address, RuntimeAgent, 4, 3)
    {:ok, bytes} = Persistence.Record.encode(tombstone)
    :ok = Store.compare_and_swap(store, key, :not_found, bytes)
    {:ok, config} = Config.open(store)

    assert {:error, :legacy_agent_record} = Persistence.load_agent(store, RuntimeAgent, address.id, opts)
    assert {:error, :legacy_agent_record} = Persistence.create_agent(store, agent, opts)
    assert {:error, :not_found} = NamespaceManifest.read(config, address.namespace)

    assert :ok = NamespaceManifest.open(config, address.namespace)
    assert {:error, :legacy_agent_record} = Persistence.save_agent(store, agent, opts)
    assert {:error, :legacy_agent_record} = Persistence.delete_agent(store, RuntimeAgent, address.id, opts)
    assert {:error, :legacy_agent_record} = Inspector.read(config, key)
    assert {:ok, ^bytes, _} = Store.read(store, key)
    refute EctoRepo.get(SQL.Agent, key)
  end

  @tag obligation: "jido.persistence.agent_backend.I2"
  test "SQL revision overflow is rejected before any write", %{store: store} do
    agent = RuntimeAgent.instantiate!(id: "last")
    scope = [namespace: "sql/limit"]
    {:ok, config} = Config.open(store)
    last = 9_223_372_036_854_775_807
    error = {:error, {:rejected, :revision_out_of_range}}

    assert ^error = Persistence.save_agent(store, agent, scope ++ [revision: last + 1])
    assert {:error, :not_found} = NamespaceManifest.read(config, scope[:namespace])
    assert :ok = Persistence.save_agent(store, agent, scope ++ [revision: last])
    assert ^error = Persistence.delete_agent(store, RuntimeAgent, agent.id, scope)
    assert {:ok, ^agent, ^last} = Persistence.load_agent_with_revision(store, RuntimeAgent, agent.id, scope)
  end

  @tag obligation: "jido.persistence.agent_backend.I1"
  test "the SQL state column supplies restored state and inspection still redacts it", %{store: store} do
    for codec <- [Codec.Term, Codec.JSON] do
      profile = [store: store, codec: codec]
      address = Address.new!(namespace: "native/#{codec}", id: "count")
      key = Persistence.agent_key(address)
      agent = RuntimeAgent.instantiate!(id: address.id, state: %{ticks: 3, events: []})

      assert :ok = Persistence.create_agent(profile, agent, namespace: address.namespace)
      assert {:error, :not_found} = Store.read(store, key)
      assert {:ok, config} = Config.open(profile)
      assert {:ok, %{checkpoint: %{agent: %{state: "[REDACTED]"}}}} = Inspector.read(config, key)

      # Change only the stored JSON in this fixture to detect a shadow snapshot.
      row = EctoRepo.get!(SQL.Agent, key)
      EctoRepo.update!(Ecto.Changeset.change(row, state: %{row.state | "ticks" => 7}))

      assert {:ok, %{state: %{ticks: 7}}} =
               Persistence.load_agent(profile, RuntimeAgent, agent.id, namespace: address.namespace)

      assert {:ok, %{checkpoint: %{agent: %{state: %{ticks: 7}}}}} = Inspector.read(config, key, full: true)
    end
  end

  @tag obligation: "jido.persistence.agent_backend.I2"
  test "a stored upgrade replaces the SQL checkpoint and both revisions together", %{store: store} do
    agent = EvolutionFixtures.agent()
    opts = [namespace: "sql/upgrade"]
    key = Persistence.agent_key(Address.new!(namespace: opts[:namespace], id: agent.id))
    assert :ok = Persistence.create_agent(store, agent, opts)
    original = EctoRepo.get!(SQL.Agent, key)

    assert {:ok, upgraded, 1} =
             Persistence.upgrade_agent(store, agent.module, agent.id, EvolutionFixtures.Upgrade, opts)

    row = EctoRepo.get!(SQL.Agent, key)
    assert %{revision: 1, agent_revision: 1, state: %{"count" => 7}} = row
    refute row.write_token == original.write_token
    assert {:ok, ^upgraded, 1} = Persistence.load_agent_with_revision(store, agent.module, agent.id, opts)
    assert {:error, :not_found} = Store.read(store, key)
  end

  @tag obligation: "jido.persistence.agent_backend.I2"
  test "only an explicit Mesh upgrade may recover a retired module from SQL", %{store: store} do
    legacy = __MODULE__.RetiredRoute
    Module.create(legacy, quote(do: def(retired?, do: true)), Macro.Env.location(__ENV__))

    on_exit(fn ->
      :code.delete(legacy)
      :code.purge(legacy)
    end)

    agent = EvolutionFixtures.agent()
    address = Address.new!(namespace: "mesh/upgrade", id: agent.id)
    key = Persistence.agent_key(address)
    gateway = mesh_gateway(store, address)
    scope = [namespace: address.namespace]
    assert :ok = Persistence.create_agent(gateway, agent, scope)
    assert {:ok, bytes, condition} = Store.read(gateway, key)
    {:ok, record} = Persistence.Record.decode(bytes)
    route = hd(record.checkpoint.agent.routes)
    old = put_in(record.checkpoint.agent.routes, [put_in(route.handler.target, legacy)])
    old = update_in(old.checkpoint.references, &Map.put(&1, legacy, <<0::128>>))
    {:ok, old_bytes} = Persistence.Record.encode(old)
    assert :ok = Store.compare_and_swap(gateway, key, condition, old_bytes)
    assert :code.delete(legacy)
    :code.purge(legacy)

    name = Atom.to_string(legacy)
    assert {:error, {:unavailable_persistence_module, ^name}} = Store.read(gateway, key)

    assert {:error, {:unavailable_persistence_module, ^name}} =
             Persistence.upgrade_agent(gateway, agent.module, agent.id, EvolutionFixtures.Upgrade, scope)

    assert {:ok, upgraded, 1} =
             Persistence.upgrade_agent(
               gateway,
               agent.module,
               agent.id,
               EvolutionFixtures.Upgrade,
               scope ++ [legacy_modules: [legacy]]
             )

    assert {:error, {:rejected, {:unavailable_persistence_module, ^name}}} =
             Store.compare_and_swap(gateway, key, :not_found, old_bytes)

    assert upgraded.routes == []
    assert {:ok, ^upgraded, 1} = Persistence.load_agent_with_revision(store, agent.module, agent.id, scope)
  end

  @tag obligation: "jido.persistence.agent_backend.I2"
  test "an authority rejecting a malformed checkpoint leaves the row and token unchanged", %{store: store} do
    address = Address.new!(namespace: "mesh/prepare", id: "bad")
    agent = RuntimeAgent.instantiate!(id: address.id)
    key = Persistence.agent_key(address)
    gateway = mesh_gateway(store, address)
    assert :ok = Persistence.create_agent(gateway, agent, namespace: address.namespace)
    assert {:ok, bytes, condition} = Store.read(gateway, key)
    {:ok, record} = Persistence.Record.decode(bytes)
    {:ok, invalid} = Persistence.Record.encode(%{record | checkpoint: %{}})

    assert {:error, {:rejected, :invalid_persistence_record}} =
             Store.compare_and_swap(gateway, key, condition, invalid)

    assert {:ok, ^bytes, ^condition} = Store.read(gateway, key)
  end

  @tag obligation: "jido.persistence.agent_backend.I2"
  test "a database error during a Mesh update keeps its uncertain outcome", %{store: store} do
    address = Address.new!(namespace: "mesh/error", id: "blocked")
    key = Persistence.agent_key(address)
    agent = RuntimeAgent.instantiate!(id: address.id)
    gateway = mesh_gateway(store, address)
    assert :ok = Persistence.create_agent(gateway, agent, namespace: address.namespace)
    assert {:ok, bytes, condition} = Store.read(gateway, key)

    EctoRepo.query!("""
    CREATE TRIGGER fail_peer_update BEFORE UPDATE ON jido_agents
    WHEN OLD.namespace = 'mesh/error'
    BEGIN SELECT RAISE(ABORT, 'failed update'); END
    """)

    assert {:error, {:indeterminate, {:ecto, _, _}}} =
             Store.compare_and_swap(gateway, key, condition, bytes)

    assert {:ok, ^bytes, ^condition} = Store.read(gateway, key)
  end

  @tag obligation: "jido.persistence.agent_backend.I2"
  test "a Mesh authority stores Agent writes in SQL and fences stale peer tokens", %{store: store} do
    address = Address.new!(namespace: "mesh/sql", id: "remote")
    key = Persistence.agent_key(address)
    agent = RuntimeAgent.instantiate!(id: address.id)
    gateway = mesh_gateway(store, address)

    assert {:ok, config} = Config.open(gateway)
    assert :ok = NamespaceManifest.open(config, address.namespace)
    assert :ok = Persistence.create_agent(gateway, agent, namespace: address.namespace)
    assert {:ok, bytes, condition} = Store.read(gateway, key)
    assert :ok = Store.compare_and_swap(gateway, key, condition, bytes)
    assert {:error, :conflict} = Store.compare_and_swap(gateway, key, condition, bytes)
    assert {:error, {:rejected, :agent_tombstone_required}} = Store.delete(gateway, key)
    assert {:error, :not_found} = Store.read(store, key)
    assert {:ok, ^agent} = Persistence.load_agent(store, RuntimeAgent, agent.id, namespace: address.namespace)
  end

  defp mesh_gateway(store, address) do
    opts = [instance: __MODULE__.Host, members: [node()], addresses: [address], store: store]
    mesh = start_supervised!({Mesh, opts})
    Mesh.options(mesh)[:persistence]
  end
end
