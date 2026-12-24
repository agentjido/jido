defmodule Jido.Cluster.InstanceManagerTest do
  use ExUnit.Case, async: true
  use Covenant.Case, component: "jido.instance", async: true

  alias Jido.Agent.Address
  alias Jido.Cluster.{InstanceManager, Topology}
  alias Jido.Instance.Mesh
  alias Jido.Persistence.ETS

  @moduletag obligation: "jido.instance.I14"
  @members [:a@host, :b@host, :c@host]

  defp manager(name, keys, members \\ @members) do
    store = {ETS, table: Module.concat(__MODULE__, name)}

    start_supervised!(
      {InstanceManager,
       name: Module.concat(__MODULE__, name), namespace: "test/keyed", keys: keys, members: members, store: store}
    )
  end

  test "the child specification keeps the authority identity and never restarts it" do
    assert %{id: {InstanceManager, Park}, restart: :temporary, start: {InstanceManager, :start_link, [opts]}} =
             InstanceManager.child_spec(name: Park, namespace: "park", keys: ["a"], members: [node()], store: nil)

    assert opts[:name] == Park
    assert_raise KeyError, fn -> InstanceManager.child_spec(namespace: "park") end
  end

  test "each key maps to the Address the authority places and the preview predicts" do
    keys = for id <- 1..30, do: "ticket-#{id}"
    manager = manager(Placement, keys)
    owners = for key <- keys, do: InstanceManager.owner_node(manager, key)

    for {key, owner} <- Enum.zip(keys, owners) do
      address = Address.new!(namespace: "test/keyed", id: key)
      assert {:ok, ^owner, 1} = Mesh.owner(manager, address)
      assert owner == Topology.owner_node("test/keyed", key, Enum.reverse(@members))
    end

    assert MapSet.new(owners) == MapSet.new(@members)
    assert {:error, :not_found} = InstanceManager.owner_node(manager, "ticket-31")
    assert {:ok, 1, @members} = InstanceManager.topology(manager)
    assert InstanceManager.options(manager)[:namespace] == "test/keyed"
    assert Topology.owner_node("test/keyed", "ticket-1", []) == nil
  end

  test "unreachable owners and missing participants return errors without side effects" do
    manager = manager(Unreachable, ["guest"], [:missing@host])
    signal = Jido.Signal.new!("park.visit", %{}, source: "/gate")

    assert {:error, {:cluster_outcome_unknown, :create}} =
             InstanceManager.create(manager, "guest", Jido.Test.ClusterGuest)

    assert {:error, :cluster_unavailable} = InstanceManager.call(manager, "guest", signal)
    assert {:error, :conflict} = InstanceManager.reconfigure(manager, 2, [node()])
    assert {:error, :cluster_unavailable} = InstanceManager.reconfigure(manager, 1, [:other@host])
    assert {:ok, 1, [:missing@host]} = InstanceManager.topology(manager)
  end

  test "a single participant creates, calls and keeps keys through a planned move" do
    name = Module.concat(__MODULE__, Single)
    manager = manager(Single, ["guest"], [node()])
    start_supervised!({Jido, InstanceManager.options(manager)})
    signal = Jido.Signal.new!("park.visit", %{}, source: "/gate")
    assert {:ok, address} = InstanceManager.create(manager, "guest", Jido.Test.ClusterGuest)
    assert address == Address.new!(namespace: "test/keyed", id: "guest")
    assert {:ok, %{status: :committed, agent_revision: 1}} = InstanceManager.call(manager, "guest", signal)
    assert {:ok, []} = InstanceManager.reconfigure(manager, 1, [node()])
    assert {:ok, %{agent_revision: 2}} = InstanceManager.call(manager, "guest", signal, turn_id: "visit-2")
    assert {:ok, pid} = Jido.resolve_agent(name, address)
    assert Jido.AgentServer.snapshot(pid).agent.state.visits == 2
    assert :ok = GenServer.stop(manager)
    assert {:error, :cluster_unavailable} = InstanceManager.call(manager, "guest", signal)
    assert {:error, :cluster_unavailable} = InstanceManager.owner_node(manager, "guest")
  end
end
