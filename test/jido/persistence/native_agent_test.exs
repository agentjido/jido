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

  setup_all do
    path = EctoSupport.database_path(:native_agent)
    start_supervised!({EctoRepo, EctoSupport.repo_start_options(path)})
    EctoSupport.migrate!()
    on_exit(fn -> EctoSupport.remove_database(path) end)
    %{store: {SQL, repo: EctoRepo}}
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
  test "a Mesh authority stores Agent writes in SQL and fences stale peer tokens", %{store: store} do
    address = Address.new!(namespace: "mesh/sql", id: "remote")
    key = Persistence.agent_key(address)
    agent = RuntimeAgent.instantiate!(id: address.id)
    opts = [instance: __MODULE__.Host, members: [node()], addresses: [address], store: store]
    mesh = start_supervised!({Mesh, opts})
    gateway = Mesh.options(mesh)[:persistence]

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
end
