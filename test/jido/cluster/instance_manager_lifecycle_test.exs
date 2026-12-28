defmodule Jido.Cluster.InstanceManagerLifecycleTest do
  use Covenant.Case, component: "jido.instance", async: true

  import Jido.Test.Eventually

  alias Jido.Cluster.InstanceManager
  alias Jido.Persistence.ETS
  alias Jido.Test.AgentServer.RuntimeBarrier
  alias Jido.Test.ClusterGuest

  @moduletag obligation: "jido.instance.I15"

  defp start_park(name, keys \\ ["guest"], members \\ [node()]) do
    instance = Module.concat(__MODULE__, name)

    namespace = "test/keyed/life/#{System.unique_integer([:positive])}"
    opts = [name: instance, namespace: namespace, keys: keys, members: members, store: {ETS, table: instance}]
    {instance, start_supervised!({InstanceManager, opts})}
  end

  defp start_guest(name) do
    {instance, manager} = start_park(name)
    start_supervised!({Jido, InstanceManager.options(manager)})
    assert {:ok, address} = InstanceManager.create(instance, "guest", ClusterGuest)
    {instance, manager, address}
  end

  defp visits(instance, key) do
    {:ok, pid} = InstanceManager.whereis(instance, key)
    Jido.AgentServer.snapshot(pid).agent.state.visits
  end

  test "a manager is reachable by name on its node and on each participant" do
    {name, manager} = start_park(Named)
    assert InstanceManager.topology(name) == InstanceManager.topology(manager)
    assert {:error, :cluster_unavailable} = InstanceManager.topology(__MODULE__.Missing)
    assert {:error, :cluster_unavailable} = InstanceManager.cast(__MODULE__.Missing, "guest", ClusterGuest.visit())
  end

  test "stats count the keys each owner holds" do
    keys = for id <- 1..30, do: "ticket-#{id}"
    members = [:a@host, :b@host, :c@host]
    {name, _manager} = start_park(Stats, keys, members)
    expected = Enum.frequencies(for key <- keys, do: InstanceManager.owner_node(name, key))

    assert {:ok,
            %{
              version: 1,
              members: ^members,
              failover: :manual,
              evicted: [],
              addresses: 30,
              owners: ^expected,
              active: 0,
              pending: false
            }} = InstanceManager.stats(name)
  end

  test "get, whereis and stop manage the resident activation and keep the saved state" do
    {name, manager} = start_park(Life)
    start_supervised!({Jido, InstanceManager.options(manager)})
    assert {:error, :not_found} = InstanceManager.whereis(name, "guest")
    assert {:ok, _} = InstanceManager.create(name, "guest", ClusterGuest)
    assert {:ok, pid} = InstanceManager.get(name, "guest")
    assert {:ok, ^pid} = InstanceManager.whereis(name, "guest")
    assert {:ok, %{agent_revision: 1}} = InstanceManager.call(name, "guest", ClusterGuest.visit())
    assert :ok = InstanceManager.stop(name, "guest")
    refute Process.alive?(pid)
    assert {:error, :not_found} = InstanceManager.whereis(name, "guest")
    assert :ok = InstanceManager.stop(name, "guest")
    assert {:ok, %{agent_revision: 2}} = InstanceManager.call(name, "guest", ClusterGuest.visit())
    assert visits(name, "guest") == 2
    assert {:error, :not_found} = InstanceManager.get(name, "missing")
  end

  test "a cast commits on the owner and keeps the admission until its Turn ends" do
    {name, _manager, _address} = start_guest(Cast)
    start_supervised!(RuntimeBarrier)
    :ok = RuntimeBarrier.arm(self())
    assert :ok = InstanceManager.cast(name, "guest", Jido.Signal.new!("park.held_visit", %{}, source: "/gate"))
    assert_receive :runtime_barrier_waiting, 5_000
    assert {:ok, %{active: 1}} = InstanceManager.stats(name)
    :ok = RuntimeBarrier.release()
    eventually(fn -> match?({:ok, %{active: 0}}, InstanceManager.stats(name)) end, timeout: 5_000)
    assert visits(name, "guest") == 1
    assert {:error, :not_found} = InstanceManager.cast(name, "missing", ClusterGuest.visit())
  end

  test "the owner replies once to a cast and rejects a stale grant before delivery" do
    {name, manager, address} = start_guest(Dispatch)

    dispatch = fn protocol, home, grant, op ->
      Jido.__cluster_dispatch__(protocol, name, home, grant, address, op, [ClusterGuest.visit()])
    end

    for {protocol, home, grant, op} <- [
          {:jido_cluster_v1, node(), manager, :cast},
          {:jido_mesh_v1, node(), {self(), 1}, :cast},
          {:jido_mesh_v1, :other@host, {manager, 1}, :cast},
          {:jido_mesh_v1, node(), {manager, 1}, :unknown},
          {:unknown, node(), {manager, 1}, :cast}
        ] do
      assert {:jido_cluster_v1, {:error, :cluster_unavailable}} = dispatch.(protocol, home, grant, op)
    end

    assert {:jido_cluster_v1, {:error, :cluster_not_home}} = dispatch.(:jido_mesh_v1, node(), {manager, 2}, :cast)
    assert {:jido_cluster_v1, :ok} = dispatch.(:jido_mesh_v1, node(), {manager, 1}, :cast)
    eventually(fn -> match?({:ok, %{active: 0}}, InstanceManager.stats(name)) end)
    assert visits(name, "guest") == 1
    refute_receive {_tag, {:ok, %{agent_revision: 1}}}
  end
end
