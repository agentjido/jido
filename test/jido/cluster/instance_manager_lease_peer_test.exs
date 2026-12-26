defmodule Jido.Cluster.InstanceManagerLeasePeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Cluster.InstanceManager

  @moduletag :tmp_dir
  @moduletag connect_peers: false

  test "a fresh node can take a released lease without knowing the previous node name", c do
    opts = [
      name: __MODULE__.Park,
      namespace: "test/lease-deploy",
      keys: ["guest"],
      store: {Jido.Persistence.File, path: c.tmp_dir},
      authority_lease: [ttl: 60_000]
    ]

    # Keep the old node name out of the new VM's atom table. The Store
    # is the only link between the two deployments.
    first = {InstanceManager, [members: [c.node_a]] ++ opts}
    assert {:ok, manager} = peer_call(c.peer_a, Supervisor, :start_child, [Jido.Supervisor, first])
    assert :ok = peer_call(c.peer_a, GenServer, :stop, [manager])

    second = {InstanceManager, [members: [c.node_b]] ++ opts}
    assert {:ok, replacement} = peer_call(c.peer_b, Supervisor, :start_child, [Jido.Supervisor, second])
    assert {:ok, 1, [owner]} = peer_call(c.peer_b, InstanceManager, :topology, [replacement])
    assert owner == c.node_b
  end
end
