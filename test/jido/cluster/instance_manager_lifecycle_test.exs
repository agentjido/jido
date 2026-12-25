defmodule Jido.Cluster.InstanceManagerLifecycleTest do
  use ExUnit.Case, async: true
  use Covenant.Case, component: "jido.instance", async: true

  import Jido.Test.Eventually

  alias Jido.Cluster.InstanceManager
  alias Jido.Persistence.ETS
  alias Jido.Test.ClusterGuest

  @moduletag obligation: "jido.instance.I15"

  defp start_park(name, keys, members) do
    instance = Module.concat(__MODULE__, name)

    manager =
      start_supervised!(
        {InstanceManager,
         name: instance, namespace: "test/keyed/life", keys: keys, members: members, store: {ETS, table: instance}}
      )

    {instance, manager}
  end

  defp visits(instance, key) do
    {:ok, pid} = InstanceManager.whereis(instance, key)
    Jido.AgentServer.snapshot(pid).agent.state.visits
  end

  test "a manager is reachable by name on its node and on each participant" do
    {name, manager} = start_park(Named, ["guest"], [node()])
    assert InstanceManager.topology(name) == InstanceManager.topology(manager)
    assert {:error, :cluster_unavailable} = InstanceManager.topology(__MODULE__.Missing)
    assert {:error, :cluster_unavailable} = InstanceManager.cast(__MODULE__.Missing, "guest", signal())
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
    {name, manager} = start_park(Life, ["guest"], [node()])
    start_supervised!({Jido, InstanceManager.options(manager)})
    assert {:error, :not_found} = InstanceManager.whereis(name, "guest")
    assert {:ok, _} = InstanceManager.create(name, "guest", ClusterGuest)
    assert {:ok, pid} = InstanceManager.get(name, "guest")
    assert {:ok, ^pid} = InstanceManager.whereis(name, "guest")
    assert {:ok, %{agent_revision: 1}} = InstanceManager.call(name, "guest", signal())
    assert :ok = InstanceManager.stop(name, "guest")
    refute Process.alive?(pid)
    assert {:error, :not_found} = InstanceManager.whereis(name, "guest")
    assert :ok = InstanceManager.stop(name, "guest")
    assert {:ok, %{agent_revision: 2}} = InstanceManager.call(name, "guest", signal())
    assert visits(name, "guest") == 2
    assert {:error, :not_found} = InstanceManager.get(name, "missing")
  end

  test "a cast commits on the owner and keeps the admission until its Turn ends" do
    {name, manager} = start_park(Cast, ["guest"], [node()])
    start_supervised!({Jido, InstanceManager.options(manager)})
    assert {:ok, _} = InstanceManager.create(name, "guest", ClusterGuest)
    assert :ok = InstanceManager.cast(name, "guest", signal("park.slow_visit", %{ms: 500}))
    assert {:ok, %{active: 1}} = InstanceManager.stats(name)
    eventually(fn -> InstanceManager.stats(name) |> elem(1) |> Map.fetch!(:active) == 0 end, timeout: 5_000)
    assert visits(name, "guest") == 1
    assert {:error, :not_found} = InstanceManager.cast(name, "missing", signal())
  end

  defp signal(type \\ "park.visit", data \\ %{}), do: Jido.Signal.new!(type, data, source: "/gate")
end
