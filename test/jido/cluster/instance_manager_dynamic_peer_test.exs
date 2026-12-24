defmodule Jido.Cluster.InstanceManagerDynamicPeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Cluster.InstanceManager
  alias Jido.Test.ClusterGuest

  @instance __MODULE__.Park
  @moduletag :tmp_dir

  test "keys created at runtime spread across members and move with a planned change", c do
    %{peer_a: a, peer_b: b, node_a: na, node_b: nb} = c

    opts = [
      name: @instance,
      namespace: "park/dynamic",
      keys: :dynamic,
      members: [na, nb],
      store: {Jido.Persistence.File, path: c.tmp_dir}
    ]

    assert {:ok, manager} = peer_call(a, Supervisor, :start_child, [Jido.Supervisor, {InstanceManager, opts}])
    options = peer_call(a, InstanceManager, :options, [manager])

    for peer <- [a, b],
        do: assert({:ok, _} = peer_call(peer, Supervisor, :start_child, [Jido.Supervisor, {Jido, options}]))

    keys = for id <- 1..12, do: "guest-#{id}"
    for key <- keys, do: assert({:ok, _} = peer_call(b, InstanceManager, :create, [@instance, key, ClusterGuest]))
    owners = Map.new(keys, &{&1, peer_call(a, InstanceManager, :owner_node, [@instance, &1])})
    on_b = for {key, ^nb} <- owners, do: key
    assert on_b != [] and length(on_b) < length(keys)

    for key <- keys,
        do: assert({:ok, %{agent_revision: 1}} = peer_call(a, InstanceManager, :call, [@instance, key, visit()]))

    assert {:ok, moved} = peer_call(a, InstanceManager, :reconfigure, [@instance, 1, [na]])
    assert moved == Enum.sort(on_b)

    for key <- keys do
      assert {:ok, %{agent_revision: 2}} = peer_call(b, InstanceManager, :call, [@instance, key, visit()])
      assert peer_call(a, InstanceManager, :owner_node, [@instance, key]) == na
    end
  end

  defp visit, do: Jido.Signal.new!("park.visit", %{}, source: "/gate")
end
