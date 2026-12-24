defmodule Jido.Cluster.InstanceManagerFailurePeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Cluster.{InstanceManager, Topology}
  alias Jido.Test.ClusterGuest

  @instance __MODULE__.Park
  @moduletag :tmp_dir

  setup c do
    %{peer_a: a, peer_b: b, node_a: na, node_b: nb} = c
    key = Enum.find_value(1..100, &if(Topology.owner_node("park", "t-#{&1}", [na, nb]) == nb, do: "t-#{&1}"))

    opts =
      [
        name: @instance,
        namespace: "park",
        keys: [key],
        members: [na, nb],
        store: {Jido.Persistence.File, path: c.tmp_dir}
      ] ++
        Map.get(c, :manager_opts, [])

    assert {:ok, manager} = peer_call(a, Supervisor, :start_child, [Jido.Supervisor, {InstanceManager, opts}])
    options = peer_call(a, InstanceManager, :options, [manager])

    for peer <- [a, b],
        do: assert({:ok, _} = peer_call(peer, Supervisor, :start_child, [Jido.Supervisor, {Jido, options}]))

    assert {:ok, address} = peer_call(a, InstanceManager, :create, [@instance, key, ClusterGuest])
    assert {:ok, %{agent_revision: 1}} = peer_call(a, InstanceManager, :call, [@instance, key, visit()])
    assert {:ok, pid} = peer_call(b, Jido, :resolve_agent, [@instance, address])
    %{key: key, address: address, worker: pid}
  end

  @tag manager_opts: [on_authority_loss: :stop]
  test "a participant cut off from the authority stops its activations and restores after reconnecting", c do
    %{peer_a: a, peer_b: b, address: address, key: key, worker: worker} = c
    cookie = disconnect(c)

    try do
      peer_eventually(fn -> not peer_call(b, Process, :alive?, [worker]) end, timeout: 5_000)
      assert {:error, :not_found} = peer_call(b, Jido, :resolve_agent, [@instance, address])
    after
      reconnect(c, cookie)
    end

    peer_eventually(fn -> match?({:ok, _}, peer_call(b, InstanceManager, :stats, [@instance])) end, timeout: 5_000)
    assert {:ok, %{agent_revision: 2}} = peer_call(a, InstanceManager, :call, [@instance, key, visit()])
    assert {:ok, restored} = peer_call(b, Jido, :resolve_agent, [@instance, address])
    assert restored != worker
  end

  test "a warm planned move activates moved keys on their new owner before any call", c do
    %{peer_a: a, peer_b: b, node_a: na, address: address, key: key, worker: worker} = c
    assert {:ok, [^key]} = peer_call(a, InstanceManager, :reconfigure, [@instance, 1, [na], [warm: true]])
    refute peer_call(b, Process, :alive?, [worker])
    assert {:ok, pid} = peer_call(a, Jido, :resolve_agent, [@instance, address])
    assert %{agent_revision: 1, work_state: :idle} = peer_call(a, Jido.AgentServer, :status, [pid])
    assert {:ok, %{agent_revision: 2}} = peer_call(b, InstanceManager, :call, [@instance, key, visit()])
    assert {:ok, ^pid} = peer_call(a, Jido, :resolve_agent, [@instance, address])
  end

  @tag manager_opts: [failover: :automatic, standby: 1]
  test "a warm standby activates a lost owner's keys at the saved revision without a call", c do
    %{peer_a: a, node_a: na, address: address} = c
    :ok = :peer.cast(c.peer_b, :erlang, :halt, [0])
    peer_eventually(fn -> peer_call(a, InstanceManager, :topology, [@instance]) == {:ok, 2, [na]} end)

    peer_eventually(fn -> match?({:ok, _}, peer_call(a, Jido, :resolve_agent, [@instance, address])) end,
      timeout: 5_000
    )

    {:ok, pid} = peer_call(a, Jido, :resolve_agent, [@instance, address])
    assert %{agent_revision: 1} = peer_call(a, Jido.AgentServer, :status, [pid])
    assert peer_call(a, Jido.AgentServer, :snapshot, [pid]).agent.state.visits == 1
  end

  defp visit, do: Jido.Signal.new!("park.visit", %{}, source: "/gate")

  defp disconnect(c) do
    cookie = peer_call(c.peer_b, Node, :get_cookie, [])
    assert true = peer_call(c.peer_a, Node, :set_cookie, [c.node_b, :blocked_from_a])
    assert true = peer_call(c.peer_b, Node, :set_cookie, [c.node_a, :blocked_from_b])
    assert true = peer_call(c.peer_b, Node, :disconnect, [c.node_a])
    peer_eventually(fn -> c.node_b not in peer_call(c.peer_a, Node, :list, []) end)
    cookie
  end

  defp reconnect(c, cookie) do
    assert true = peer_call(c.peer_a, Node, :set_cookie, [c.node_b, cookie])
    assert true = peer_call(c.peer_b, Node, :set_cookie, [c.node_a, cookie])
    peer_eventually(fn -> peer_call(c.peer_a, Node, :connect, [c.node_b]) == true end)
  end
end
