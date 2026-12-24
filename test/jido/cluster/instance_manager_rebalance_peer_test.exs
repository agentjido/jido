defmodule Jido.Cluster.InstanceManagerRebalancePeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Cluster.{InstanceManager, Topology}
  alias Jido.Test.ClusterGuest

  @instance __MODULE__.Park
  @moduletag :tmp_dir

  setup c do
    %{node_a: na, node_b: nb} = c
    keys = for n <- 1..12, do: "t-#{n}"
    {joining, staying} = Enum.split_with(keys, &(Topology.owner_node("park", &1, [na, nb]) == nb))
    assert joining != [] and staying != []
    %{keys: keys, joining: joining, staying: staying}
  end

  # Starts the authority on A and a participant on each given peer. B is
  # connected either way but runs the instance only when listed.
  defp start_park(c, opts, peers \\ [:peer_a]) do
    spec = [name: @instance, namespace: "park", keys: c.keys, store: {Jido.Persistence.File, path: c.tmp_dir}] ++ opts
    assert {:ok, manager} = peer_call(c.peer_a, Supervisor, :start_child, [Jido.Supervisor, {InstanceManager, spec}])
    options = peer_call(c.peer_a, InstanceManager, :options, [manager])
    for peer <- peers, do: start_jido(c[peer], options)

    for key <- c.keys do
      assert {:ok, _} = peer_call(c.peer_a, InstanceManager, :create, [@instance, key, ClusterGuest])
      assert {:ok, %{agent_revision: 1}} = peer_call(c.peer_a, InstanceManager, :call, [@instance, key, visit()])
    end

    options
  end

  defp start_jido(peer, options),
    do: assert({:ok, _} = peer_call(peer, Supervisor, :start_child, [Jido.Supervisor, {Jido, options}]))

  test "a candidate joins once it runs the instance and takes only the keys it wins", c do
    %{peer_a: a, peer_b: b, node_a: na, node_b: nb} = c
    options = start_park(c, members: [na], rebalance: [candidates: [nb], cooldown: 100])
    staying = for key <- c.staying, do: {key, resident(a, key)}

    assert {:ok, 1, [^na]} = peer_call(a, InstanceManager, :topology, [@instance])
    assert {:ok, %{joining: [^nb]}} = peer_call(a, InstanceManager, :stats, [@instance])

    start_jido(b, options)
    peer_eventually(fn -> peer_call(a, InstanceManager, :topology, [@instance]) == {:ok, 2, Enum.sort([na, nb])} end)

    for key <- c.joining do
      assert peer_call(a, InstanceManager, :owner_node, [@instance, key]) == nb
      assert {:ok, %{agent_revision: 2}} = peer_call(a, InstanceManager, :call, [@instance, key, visit()])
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
    start_jido(b, options)
    Process.sleep(400)
    assert {:ok, 1, [^na]} = peer_call(a, InstanceManager, :topology, [@instance])
    assert {:ok, %{joining: []}} = peer_call(a, InstanceManager, :stats, [@instance])
  end

  test "a busy moving key delays the join until a later attempt", c do
    %{peer_a: a, peer_b: b, node_a: na, node_b: nb, joining: [key | _]} = c
    options = start_park(c, members: [na], rebalance: [candidates: [nb], cooldown: 100])
    slow = Jido.Signal.new!("park.slow_visit", %{ms: 1_500}, source: "/gate")
    assert :ok = peer_call(a, InstanceManager, :cast, [@instance, key, slow])
    start_jido(b, options)

    Process.sleep(600)
    assert {:ok, 1, [^na]} = peer_call(a, InstanceManager, :topology, [@instance])
    assert {:ok, %{joining: [^nb], active: 1}} = peer_call(a, InstanceManager, :stats, [@instance])

    peer_eventually(fn -> peer_call(a, InstanceManager, :topology, [@instance]) == {:ok, 2, Enum.sort([na, nb])} end,
      timeout: 5_000
    )

    assert peer_call(a, InstanceManager, :owner_node, [@instance, key]) == nb
    assert {:ok, %{agent_revision: 3}} = peer_call(a, InstanceManager, :call, [@instance, key, visit()])
  end

  test "an evicted candidate never rejoins after it reconnects", c do
    %{peer_a: a, peer_b: b, node_a: na, node_b: nb} = c
    spec = [members: [na, nb], failover: :automatic, rebalance: [candidates: [nb], cooldown: 50]]
    start_park(c, spec, [:peer_a, :peer_b])
    cookie = peer_call(b, Node, :get_cookie, [])
    assert true = peer_call(a, Node, :set_cookie, [nb, :blocked_from_a])
    assert true = peer_call(b, Node, :set_cookie, [na, :blocked_from_b])
    assert true = peer_call(b, Node, :disconnect, [na])
    peer_eventually(fn -> peer_call(a, InstanceManager, :topology, [@instance]) == {:ok, 2, [na]} end)

    assert true = peer_call(a, Node, :set_cookie, [nb, cookie])
    assert true = peer_call(b, Node, :set_cookie, [na, cookie])
    peer_eventually(fn -> peer_call(a, Node, :connect, [nb]) == true end)

    Process.sleep(400)
    assert {:ok, 2, [^na]} = peer_call(a, InstanceManager, :topology, [@instance])
    assert {:ok, %{joining: [], evicted: [^nb]}} = peer_call(a, InstanceManager, :stats, [@instance])
  end

  defp resident(peer, key) do
    {:ok, pid} = peer_call(peer, InstanceManager, :whereis, [@instance, key])
    pid
  end

  defp visit, do: Jido.Signal.new!("park.visit", %{}, source: "/gate")
end
