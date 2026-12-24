defmodule Jido.Cluster.InstanceManagerPeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false
  use Covenant.Case, component: "jido.instance", async: false

  alias Jido.Cluster.{InstanceManager, Topology}
  alias Jido.Test.ClusterGuest

  @instance __MODULE__.Park
  @moduletag :tmp_dir
  @moduletag obligation: "jido.instance.I14"

  setup c do
    %{peer_a: a, peer_b: b, node_a: na, node_b: nb} = c

    key =
      Enum.find_value(1..100, fn id ->
        key = "ticket-#{id}"
        if Topology.owner_node("park", key, [na, nb]) == nb, do: key
      end)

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

    assert ^nb = peer_call(a, InstanceManager, :owner_node, [manager, key])
    assert {:ok, address} = peer_call(a, InstanceManager, :create, [manager, key, ClusterGuest])
    signal = Jido.Signal.new!("park.visit", %{}, source: "/gate")

    assert {:ok, %{status: :committed, agent_revision: 1}} =
             peer_call(a, InstanceManager, :call, [manager, key, signal])

    assert {:ok, old} = peer_call(b, Jido, :resolve_agent, [@instance, address])
    %{manager: manager, key: key, address: address, old: old, signal: signal}
  end

  test "routes by key across two nodes and restores a guest after a planned move", c do
    %{peer_a: a, peer_b: b, node_a: na, manager: manager, key: key, address: address, signal: signal} = c
    assert {:ok, [^key]} = peer_call(a, InstanceManager, :reconfigure, [manager, 1, [na]])
    refute peer_call(b, Process, :alive?, [c.old])
    assert {:error, :conflict} = peer_call(a, InstanceManager, :reconfigure, [manager, 1, [na]])
    assert {:ok, 2, [^na]} = peer_call(a, InstanceManager, :topology, [manager])
    opts = [turn_id: signal.id, result_handoff: true]

    assert {:ok, %{status: :committed, agent_revision: 2} = result} =
             peer_call(b, InstanceManager, :call, [manager, key, signal, opts])

    assert {:ok, ^result} = peer_call(b, Jido, :turn_result, [@instance, address, signal.id])
    assert {:ok, new} = peer_call(a, Jido, :resolve_agent, [@instance, address])
    assert peer_call(a, Jido.AgentServer, :snapshot, [new]).agent.state.visits == 2
    assert {:error, :not_found} = peer_call(a, InstanceManager, :owner_node, [manager, "missing"])
  end

  @tag :automatic
  test "an unplanned owner loss restores the keyed guest on the surviving node and evicts the lost node", c do
    %{peer_a: a, node_a: na, node_b: nb, manager: manager, key: key, address: address} = c
    :ok = :peer.cast(c.peer_b, :erlang, :halt, [0])
    peer_eventually(fn -> peer_call(a, InstanceManager, :topology, [manager]) == {:ok, 2, [na]} end)
    assert {:error, :evicted_member} = peer_call(a, InstanceManager, :reconfigure, [manager, 2, [na, nb]])
    assert peer_call(a, InstanceManager, :owner_node, [manager, key]) == na
    signal = Jido.Signal.new!("park.visit", %{}, source: "/second-gate")

    assert {:ok, %{status: :committed, agent_revision: 2}} =
             peer_call(a, InstanceManager, :call, [manager, key, signal])

    assert {:ok, new} = peer_call(a, Jido, :resolve_agent, [@instance, address])
    assert peer_call(a, Jido.AgentServer, :snapshot, [new]).agent.state.visits == 2
  end
end
