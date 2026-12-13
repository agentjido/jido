defmodule Jido.Instance.MeshPeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Agent.Address
  alias Jido.Instance.Mesh

  test "an authority outside the owner set waits for a new owner after the last member is lost", c do
    address = Address.new!(namespace: "test/mesh/empty", id: "1")

    spec =
      {Mesh,
       instance: __MODULE__.Host,
       members: [c.node_b],
       addresses: [address],
       failover: :automatic,
       store: {Jido.Persistence.ETS, table: __MODULE__}}

    assert {:ok, mesh} = peer_call(c.peer_a, Supervisor, :start_child, [Jido.Supervisor, spec])
    options = peer_call(c.peer_a, Mesh, :options, [mesh])
    assert {:ok, _} = peer_call(c.peer_a, Supervisor, :start_child, [Jido.Supervisor, {Jido, options}])
    assert {:ok, host, 1} = peer_call(c.peer_a, Mesh, :owner, [mesh, address])
    assert host == c.node_b

    :ok = :peer.stop(c.peer_b)
    peer_eventually(fn -> peer_call(c.peer_a, Mesh, :topology, [mesh]) == {:ok, 2, []} end, timeout: 5_000)
    assert {:error, :cluster_unavailable} = peer_call(c.peer_a, Mesh, :owner, [mesh, address])
    assert {:error, :conflict} = peer_call(c.peer_a, Mesh, :reconfigure, [mesh, 1, [c.node_a]])
    assert {:ok, [^address]} = peer_call(c.peer_a, Mesh, :reconfigure, [mesh, 2, [c.node_a]])
    assert {:ok, replacement, 3} = peer_call(c.peer_a, Mesh, :owner, [mesh, address])
    assert replacement == c.node_a
  end
end
