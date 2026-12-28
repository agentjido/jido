defmodule Jido.Cluster.InstanceManagerFailurePeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Cluster.InstanceManager
  alias Jido.Test.{ClusterGuest, ClusterPeers}

  @instance __MODULE__.Park
  @moduletag :tmp_dir

  setup c, do: ClusterPeers.visited_guest(c, @instance, :name)

  @tag manager_opts: [on_authority_loss: :stop]
  test "a participant cut off from the authority stops its activations and restores after reconnecting", c do
    %{peer_a: a, peer_b: b, address: address, key: key, worker: worker} = c

    ClusterPeers.disconnected(c, fn ->
      peer_eventually(fn -> not peer_call(b, Process, :alive?, [worker]) end, timeout: 5_000)
      assert {:error, :not_found} = peer_call(b, Jido, :resolve_agent, [@instance, address])
    end)

    peer_eventually(fn -> match?({:ok, _}, peer_call(b, InstanceManager, :stats, [@instance])) end, timeout: 5_000)
    assert {:ok, %{agent_revision: 2}} = peer_call(a, InstanceManager, :call, [@instance, key, ClusterGuest.visit()])
    assert {:ok, restored} = peer_call(b, Jido, :resolve_agent, [@instance, address])
    assert restored != worker
  end

  test "a warm planned move activates moved keys on their new owner before any call", c do
    %{peer_a: a, peer_b: b, node_a: na, address: address, key: key, worker: worker} = c
    assert {:ok, [^key]} = peer_call(a, InstanceManager, :reconfigure, [@instance, 1, [na], [warm: true]])
    refute peer_call(b, Process, :alive?, [worker])
    assert {:ok, pid} = peer_call(a, Jido, :resolve_agent, [@instance, address])
    assert %{agent_revision: 1, work_state: :idle} = peer_call(a, Jido.AgentServer, :status, [pid])
    assert {:ok, %{agent_revision: 2}} = peer_call(b, InstanceManager, :call, [@instance, key, ClusterGuest.visit()])
    assert {:ok, ^pid} = peer_call(a, Jido, :resolve_agent, [@instance, address])
  end

  @tag manager_opts: [failover: :automatic, standby: 1]
  test "a warm standby activates a lost owner's keys at the saved revision without a call", c do
    %{peer_a: a, address: address} = c
    ClusterPeers.lose_owner(c)

    peer_eventually(fn -> match?({:ok, _}, peer_call(a, Jido, :resolve_agent, [@instance, address])) end,
      timeout: 5_000
    )

    {:ok, pid} = peer_call(a, Jido, :resolve_agent, [@instance, address])
    assert %{agent_revision: 1} = peer_call(a, Jido.AgentServer, :status, [pid])
    assert peer_call(a, Jido.AgentServer, :snapshot, [pid]).agent.state.visits == 1
  end
end
