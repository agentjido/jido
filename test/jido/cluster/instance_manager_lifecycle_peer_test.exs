defmodule Jido.Cluster.InstanceManagerLifecyclePeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Cluster.InstanceManager
  alias Jido.Test.{ClusterGuest, ClusterPeers}

  @instance __MODULE__.Park
  @moduletag :tmp_dir

  setup c, do: ClusterPeers.remote_guest(c, @instance, :name)

  test "a participant reaches the manager by instance name and manages a key on another node", c do
    %{peer_a: a, peer_b: b, node_b: nb, key: key} = c
    assert {:ok, pid} = peer_call(a, InstanceManager, :get, [@instance, key])
    assert node(pid) == nb
    assert {:ok, ^pid} = peer_call(b, InstanceManager, :whereis, [@instance, key])
    assert :ok = peer_call(a, InstanceManager, :stop, [@instance, key])
    refute peer_call(b, Process, :alive?, [pid])
    assert {:error, :not_found} = peer_call(a, InstanceManager, :whereis, [@instance, key])
    assert {:ok, %{agent_revision: 1}} = peer_call(b, InstanceManager, :call, [@instance, key, ClusterGuest.visit()])
    assert {:ok, %{owners: %{^nb => 1}, version: 1}} = peer_call(b, InstanceManager, :stats, [@instance])
  end

  test "a cast from another node commits on the owner and holds a planned move until its Turn ends", c do
    %{peer_a: a, peer_b: b, node_a: na, key: key} = c
    assert {:ok, old} = peer_call(b, InstanceManager, :get, [@instance, key])

    ClusterPeers.suspended(b, old, fn ->
      assert :ok = peer_call(a, InstanceManager, :cast, [@instance, key, ClusterGuest.visit()])
      assert {:error, :cluster_busy} = peer_call(a, InstanceManager, :reconfigure, [@instance, 1, [na]])
    end)

    await_idle(a)
    assert peer_call(b, Jido.AgentServer, :snapshot, [old]).agent.state.visits == 1
    assert {:ok, [^key]} = peer_call(a, InstanceManager, :reconfigure, [@instance, 1, [na]])
    refute peer_call(b, Process, :alive?, [old])
    assert {:ok, %{owners: %{^na => 1}, version: 2}} = peer_call(a, InstanceManager, :stats, [@instance])
    assert :ok = peer_call(b, InstanceManager, :cast, [@instance, key, ClusterGuest.visit()])
    await_idle(a)
    assert {:ok, new} = peer_call(a, InstanceManager, :whereis, [@instance, key])
    assert node(new) == na
    assert peer_call(a, Jido.AgentServer, :snapshot, [new]).agent.state.visits == 2
  end

  @tag manager_opts: [failover: :automatic]
  test "after the owner is lost a cast commits once on the survivor and stats show the eviction", c do
    %{peer_a: a, node_a: na, node_b: nb, key: key} = c
    assert {:ok, %{agent_revision: 1}} = peer_call(a, InstanceManager, :call, [@instance, key, ClusterGuest.visit()])
    ClusterPeers.lose_owner(c)
    assert :ok = peer_call(a, InstanceManager, :cast, [@instance, key, ClusterGuest.visit()])

    await_idle(a)
    assert {:ok, pid} = peer_call(a, InstanceManager, :whereis, [@instance, key])
    assert peer_call(a, Jido.AgentServer, :snapshot, [pid]).agent.state.visits == 2
    assert {:ok, %{evicted: [^nb], owners: %{^na => 1}}} = peer_call(a, InstanceManager, :stats, [@instance])
  end

  defp await_idle(peer) do
    peer_eventually(fn -> match?({:ok, %{active: 0}}, peer_call(peer, InstanceManager, :stats, [@instance])) end,
      timeout: 5_000
    )
  end
end
