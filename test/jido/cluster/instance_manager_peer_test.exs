defmodule Jido.Cluster.InstanceManagerPeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Cluster.{InstanceManager, Topology}
  alias Jido.Test.ClusterGuest

  @instance __MODULE__.Park
  @moduletag :tmp_dir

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

  test "a different participant acknowledges a retained result on the owner and unblocks the key", c do
    %{peer_a: a, peer_b: b, node_b: nb, manager: manager, key: key, address: address, signal: signal} = c
    opts = [turn_id: signal.id, result_handoff: true]
    assert {:ok, result} = peer_call(a, InstanceManager, :call, [manager, key, signal, opts])
    next = Jido.Signal.new!("park.visit", %{}, source: "/next")

    for peer <- [a, b] do
      assert {:error, :result_acknowledgement_required} = peer_call(peer, Jido, :call, [@instance, address, next])
    end

    # Hold the worker at the idle check. A planned move must wait for the
    # acknowledgement to finish on this owner, including reactivation.
    assert :ok = peer_call(b, :sys, :suspend, [c.old])
    ack = Task.async(fn -> peer_call(a, Jido, :acknowledge_turn_result, [@instance, address, result.turn_id]) end)

    try do
      peer_eventually(fn -> match?({:ok, %{active: 1}}, peer_call(a, InstanceManager, :stats, [manager])) end)
      assert {:error, :cluster_busy} = peer_call(a, InstanceManager, :reconfigure, [manager, 1, [c.node_a]])
    after
      assert :ok = peer_call(b, :sys, :resume, [c.old])
    end

    assert :ok = Task.await(ack)
    assert {:error, :not_found} = peer_call(b, Jido, :turn_result, [@instance, address, result.turn_id])
    assert {:ok, restored} = peer_call(b, Jido, :resolve_agent, [@instance, address])
    assert node(restored) == nb
    refute restored == c.old
    assert {:error, :not_found} = peer_call(a, Jido, :resolve_agent, [@instance, address])
    assert {:ok, %{agent_revision: 3}} = peer_call(a, Jido, :call, [@instance, address, next])
  end

  test "routes by key across two nodes and restores a guest after a planned move", c do
    %{peer_a: a, peer_b: b, node_a: na, manager: manager, key: key, address: address, signal: signal} = c
    assert {:ok, _, epoch} = peer_call(a, Jido.Instance.Mesh, :owner, [manager, address])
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

    # Reject both the former owner and a stale grant delivered to the current owner.
    for {peer, home} <- [{b, c.node_b}, {a, na}] do
      request = [:jido_mesh_v1, @instance, home, {manager, epoch}, address, :acknowledge_turn_result, [signal.id]]
      assert {:jido_cluster_v1, {:error, :cluster_not_home}} = peer_call(peer, Jido, :__cluster_dispatch__, request)
    end

    assert {:ok, ^new} = peer_call(a, Jido, :resolve_agent, [@instance, address])
    assert {:ok, ^result} = peer_call(b, Jido, :turn_result, [@instance, address, signal.id])
    assert :ok = peer_call(b, Jido, :acknowledge_turn_result, [@instance, address, result.turn_id])
    assert {:error, :not_found} = peer_call(b, Jido, :turn_result, [@instance, address, signal.id])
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
