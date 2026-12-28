defmodule Jido.Cluster.InstanceManagerRebalancePeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Cluster.InstanceManager
  alias Jido.Test.{ClusterGuest, ClusterPeers}

  @instance __MODULE__.Park
  @moduletag :tmp_dir

  setup c do
    joining = ClusterPeers.keys_on(c, "park", c.node_b, 6)
    staying = ClusterPeers.keys_on(c, "park", c.node_a, 6)
    %{keys: joining ++ staying, joining: joining, staying: staying}
  end

  # Starts the authority on A and a participant on each given peer. B is
  # connected either way but runs the instance only when listed.
  defp start_park(c, opts, peers \\ [:peer_a]) do
    {_, options} = ClusterPeers.start_cluster(c, @instance, [keys: c.keys] ++ opts, peers)

    for key <- c.keys do
      assert {:ok, _} = peer_call(c.peer_a, InstanceManager, :create, [@instance, key, ClusterGuest])

      assert {:ok, %{agent_revision: 1}} =
               peer_call(c.peer_a, InstanceManager, :call, [@instance, key, ClusterGuest.visit()])
    end

    options
  end

  test "a candidate joins once it runs the instance and takes only the keys it wins", c do
    %{peer_a: a, peer_b: b, node_a: na, node_b: nb} = c
    options = start_park(c, members: [na], rebalance: [candidates: [nb], cooldown: 100])
    staying = for key <- c.staying, do: {key, resident(a, key)}

    assert {:ok, 1, [^na]} = peer_call(a, InstanceManager, :topology, [@instance])
    assert {:ok, %{joining: [^nb]}} = peer_call(a, InstanceManager, :stats, [@instance])

    ClusterPeers.start_jido(b, options)
    peer_eventually(fn -> peer_call(a, InstanceManager, :topology, [@instance]) == {:ok, 2, Enum.sort([na, nb])} end)

    for key <- c.joining do
      assert peer_call(a, InstanceManager, :owner_node, [@instance, key]) == nb
      assert {:ok, %{agent_revision: 2}} = peer_call(a, InstanceManager, :call, [@instance, key, ClusterGuest.visit()])
    end

    for {key, pid} <- staying do
      assert peer_call(a, InstanceManager, :owner_node, [@instance, key]) == na
      assert resident(a, key) == pid
    end

    assert {:ok, %{joining: []}} = peer_call(a, InstanceManager, :stats, [@instance])
  end

  test "a non-candidate node never joins", c do
    %{peer_a: a, peer_b: b, node_a: na} = c
    options = start_park(c, members: [na], rebalance: [candidates: [:"nobody@127.0.0.1"], cooldown: 50])
    ClusterPeers.start_jido(b, options)
    assert {:ok, %{joining: []}} = peer_call(b, InstanceManager, :stats, [@instance])
    assert {:ok, 1, [^na]} = peer_call(a, InstanceManager, :topology, [@instance])
    assert {:ok, %{joining: []}} = peer_call(a, InstanceManager, :stats, [@instance])
  end

  test "a busy moving key delays the join until a later attempt", c do
    %{peer_a: a, peer_b: b, node_a: na, node_b: nb, joining: [key | _]} = c
    options = start_park(c, members: [na], rebalance: [candidates: [nb], cooldown: 100])

    ClusterPeers.suspended(a, resident(a, key), fn ->
      assert :ok = peer_call(a, InstanceManager, :cast, [@instance, key, ClusterGuest.visit()])
      ClusterPeers.start_jido(b, options)

      assert {:error, :cluster_busy} = peer_call(a, InstanceManager, :reconfigure, [@instance, 1, [na, nb]])
      assert {:ok, 1, [^na]} = peer_call(a, InstanceManager, :topology, [@instance])
      assert {:ok, %{joining: [^nb], active: 1}} = peer_call(a, InstanceManager, :stats, [@instance])
    end)

    peer_eventually(fn -> peer_call(a, InstanceManager, :topology, [@instance]) == {:ok, 2, Enum.sort([na, nb])} end,
      timeout: 5_000
    )

    assert peer_call(a, InstanceManager, :owner_node, [@instance, key]) == nb
    assert {:ok, %{agent_revision: 3}} = peer_call(a, InstanceManager, :call, [@instance, key, ClusterGuest.visit()])
  end

  test "an evicted candidate never rejoins after it reconnects", c do
    %{peer_a: a, peer_b: b, node_a: na, node_b: nb} = c
    spec = [members: [na, nb], failover: :automatic, rebalance: [candidates: [nb], cooldown: 50]]
    start_park(c, spec, [:peer_a, :peer_b])

    ClusterPeers.disconnected(c, fn ->
      peer_eventually(fn -> peer_call(a, InstanceManager, :topology, [@instance]) == {:ok, 2, [na]} end)
    end)

    # A request from B reaches the authority after its nodeup event.
    assert {:ok, %{joining: [], evicted: [^nb]}} = peer_call(b, InstanceManager, :stats, [@instance])
    assert {:ok, 2, [^na]} = peer_call(a, InstanceManager, :topology, [@instance])
    assert {:ok, %{joining: [], evicted: [^nb]}} = peer_call(a, InstanceManager, :stats, [@instance])
  end

  defp resident(peer, key) do
    {:ok, pid} = peer_call(peer, InstanceManager, :whereis, [@instance, key])
    pid
  end
end
