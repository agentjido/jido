defmodule Jido.Cluster.InstanceManagerDynamicPeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Cluster.InstanceManager
  alias Jido.Test.{ClusterGuest, ClusterPeers}

  @instance __MODULE__.Park
  @moduletag :tmp_dir

  test "keys created at runtime spread across members and move with a planned change", c do
    %{peer_a: a, peer_b: b, node_a: na, node_b: nb} = c

    ClusterPeers.start_cluster(c, @instance, namespace: "park/dynamic", keys: :dynamic)
    on_a = ClusterPeers.keys_on(c, "park/dynamic", na, 6)
    on_b = ClusterPeers.keys_on(c, "park/dynamic", nb, 6)

    for {owner, keys} <- [{na, on_a}, {nb, on_b}], key <- keys do
      assert {:ok, _} = peer_call(b, InstanceManager, :create, [@instance, key, ClusterGuest])
      assert peer_call(a, InstanceManager, :owner_node, [@instance, key]) == owner
    end

    for key <- on_a ++ on_b do
      assert {:ok, %{agent_revision: 1}} = peer_call(a, InstanceManager, :call, [@instance, key, ClusterGuest.visit()])
    end

    assert {:ok, moved} = peer_call(a, InstanceManager, :reconfigure, [@instance, 1, [na]])
    assert moved == Enum.sort(on_b)

    for key <- on_a ++ on_b do
      assert {:ok, %{agent_revision: 2}} = peer_call(b, InstanceManager, :call, [@instance, key, ClusterGuest.visit()])
      assert peer_call(a, InstanceManager, :owner_node, [@instance, key]) == na
    end
  end
end
