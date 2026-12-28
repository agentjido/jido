defmodule Jido.Cluster.InstanceManagerPeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Cluster.InstanceManager
  alias Jido.Test.ClusterPeers

  @instance __MODULE__.Park
  @moduletag :tmp_dir

  setup c, do: ClusterPeers.visited_guest(c, @instance, :pid)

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
    ack =
      ClusterPeers.suspended(b, c.worker, fn ->
        task = Task.async(fn -> peer_call(a, Jido, :acknowledge_turn_result, [@instance, address, result.turn_id]) end)
        peer_eventually(fn -> match?({:ok, %{active: 1}}, peer_call(a, InstanceManager, :stats, [manager])) end)
        assert {:error, :cluster_busy} = peer_call(a, InstanceManager, :reconfigure, [manager, 1, [c.node_a]])
        task
      end)

    assert :ok = Task.await(ack)
    assert {:error, :not_found} = peer_call(b, Jido, :turn_result, [@instance, address, result.turn_id])
    assert {:ok, restored} = peer_call(b, Jido, :resolve_agent, [@instance, address])
    assert node(restored) == nb
    refute restored == c.worker
    assert {:error, :not_found} = peer_call(a, Jido, :resolve_agent, [@instance, address])
    assert {:ok, %{agent_revision: 3}} = peer_call(a, Jido, :call, [@instance, address, next])
  end

  test "routes by key across two nodes and restores a guest after a planned move", c do
    %{peer_a: a, peer_b: b, node_a: na, manager: manager, key: key, address: address, signal: signal} = c
    assert {:ok, _, epoch} = peer_call(a, Jido.Instance.Mesh, :owner, [manager, address])
    assert {:ok, [^key]} = peer_call(a, InstanceManager, :reconfigure, [manager, 1, [na]])
    refute peer_call(b, Process, :alive?, [c.worker])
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

  @tag manager_opts: [failover: :automatic]
  test "an unplanned owner loss restores the keyed guest on the surviving node and evicts the lost node", c do
    %{peer_a: a, node_a: na, node_b: nb, manager: manager, key: key, address: address} = c
    ClusterPeers.lose_owner(c)
    assert {:error, :evicted_member} = peer_call(a, InstanceManager, :reconfigure, [manager, 2, [na, nb]])
    assert peer_call(a, InstanceManager, :owner_node, [manager, key]) == na
    signal = Jido.Signal.new!("park.visit", %{}, source: "/second-gate")

    assert {:ok, %{status: :committed, agent_revision: 2}} =
             peer_call(a, InstanceManager, :call, [manager, key, signal])

    assert {:ok, new} = peer_call(a, Jido, :resolve_agent, [@instance, address])
    assert peer_call(a, Jido.AgentServer, :snapshot, [new]).agent.state.visits == 2
  end
end
