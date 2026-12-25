defmodule Jido.Cluster.InstanceManagerLifecyclePeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Cluster.{InstanceManager, Topology}
  alias Jido.Test.ClusterGuest

  @instance __MODULE__.Park
  @moduletag :tmp_dir

  setup c do
    %{peer_a: a, peer_b: b, node_a: na, node_b: nb} = c
    key = Enum.find_value(1..100, &if(Topology.owner_node("park", "t-#{&1}", [na, nb]) == nb, do: "t-#{&1}"))

    opts = [
      name: @instance,
      namespace: "park",
      keys: [key],
      members: [na, nb],
      store: {Jido.Persistence.File, path: c.tmp_dir}
    ]

    opts = if c[:automatic], do: Keyword.put(opts, :failover, :automatic), else: opts

    assert {:ok, manager} = peer_call(a, Supervisor, :start_child, [Jido.Supervisor, {InstanceManager, opts}])
    options = peer_call(a, InstanceManager, :options, [manager])

    for peer <- [a, b],
        do: assert({:ok, _} = peer_call(peer, Supervisor, :start_child, [Jido.Supervisor, {Jido, options}]))

    assert {:ok, _} = peer_call(a, InstanceManager, :create, [@instance, key, ClusterGuest])
    %{manager: manager, key: key}
  end

  test "a participant reaches the manager by instance name and manages a key on another node", c do
    %{peer_a: a, peer_b: b, node_b: nb, key: key} = c
    assert {:ok, pid} = peer_call(a, InstanceManager, :get, [@instance, key])
    assert node(pid) == nb
    assert {:ok, ^pid} = peer_call(b, InstanceManager, :whereis, [@instance, key])
    assert :ok = peer_call(a, InstanceManager, :stop, [@instance, key])
    refute peer_call(b, Process, :alive?, [pid])
    assert {:error, :not_found} = peer_call(a, InstanceManager, :whereis, [@instance, key])
    assert {:ok, %{agent_revision: 1}} = peer_call(b, InstanceManager, :call, [@instance, key, visit()])
    assert {:ok, %{owners: %{^nb => 1}, version: 1}} = peer_call(b, InstanceManager, :stats, [@instance])
  end

  test "a cast from another node commits on the owner and holds a planned move until its Turn ends", c do
    %{peer_a: a, peer_b: b, node_a: na, key: key} = c
    slow = Jido.Signal.new!("park.slow_visit", %{ms: 1_000}, source: "/gate")
    assert :ok = peer_call(a, InstanceManager, :cast, [@instance, key, slow])
    assert {:error, :cluster_busy} = peer_call(a, InstanceManager, :reconfigure, [@instance, 1, [na]])
    peer_eventually(fn -> match?({:ok, _}, peer_call(b, InstanceManager, :whereis, [@instance, key])) end)
    {:ok, old} = peer_call(b, InstanceManager, :whereis, [@instance, key])
    peer_eventually(fn -> peer_call(b, Jido.AgentServer, :snapshot, [old]).agent.state.visits == 1 end, timeout: 5_000)

    peer_eventually(fn -> match?({:ok, %{active: 0}}, peer_call(a, InstanceManager, :stats, [@instance])) end,
      timeout: 5_000
    )

    assert {:ok, [^key]} = peer_call(a, InstanceManager, :reconfigure, [@instance, 1, [na]])
    refute peer_call(b, Process, :alive?, [old])
    assert {:ok, %{owners: %{^na => 1}, version: 2}} = peer_call(a, InstanceManager, :stats, [@instance])
    assert :ok = peer_call(b, InstanceManager, :cast, [@instance, key, visit()])
    peer_eventually(fn -> match?({:ok, _}, peer_call(a, InstanceManager, :whereis, [@instance, key])) end)
    {:ok, new} = peer_call(a, InstanceManager, :whereis, [@instance, key])
    assert node(new) == na
    peer_eventually(fn -> peer_call(a, Jido.AgentServer, :snapshot, [new]).agent.state.visits == 2 end, timeout: 5_000)
  end

  @tag :automatic
  test "after the owner is lost a cast commits once on the survivor and stats show the eviction", c do
    %{peer_a: a, node_a: na, node_b: nb, key: key} = c
    assert {:ok, %{agent_revision: 1}} = peer_call(a, InstanceManager, :call, [@instance, key, visit()])
    :ok = :peer.cast(c.peer_b, :erlang, :halt, [0])
    peer_eventually(fn -> peer_call(a, InstanceManager, :topology, [@instance]) == {:ok, 2, [na]} end)
    assert :ok = peer_call(a, InstanceManager, :cast, [@instance, key, visit()])

    peer_eventually(fn -> match?({:ok, %{active: 0}}, peer_call(a, InstanceManager, :stats, [@instance])) end,
      timeout: 5_000
    )

    assert {:ok, pid} = peer_call(a, InstanceManager, :whereis, [@instance, key])
    assert peer_call(a, Jido.AgentServer, :snapshot, [pid]).agent.state.visits == 2
    assert {:ok, %{evicted: [^nb], owners: %{^na => 1}}} = peer_call(a, InstanceManager, :stats, [@instance])
  end

  defp visit, do: Jido.Signal.new!("park.visit", %{}, source: "/gate")
end
