defmodule Jido.Test.ClusterPeers do
  @moduledoc false
  import ExUnit.Assertions
  import Jido.Test.AgentServer.PeerCase, only: [peer_call: 4, peer_eventually: 1]

  alias Jido.Cluster.{InstanceManager, Topology}
  alias Jido.Test.ClusterGuest

  # Node names vary between runs. A fixed list of IDs can all land on one peer.
  def keys_on(c, namespace, owner, count) do
    members = [c.node_a, c.node_b]

    keys =
      1..1024
      |> Stream.map(&"ticket-#{&1}")
      |> Stream.filter(&(Topology.owner_node(namespace, &1, members) == owner))
      |> Enum.take(count)

    assert length(keys) == count
    keys
  end

  # The authority runs on A. Pick a guest whose initial owner is B.
  def remote_guest(c, instance, via) do
    [key] = keys_on(c, "park", c.node_b, 1)
    opts = Keyword.put(Map.get(c, :manager_opts, []), :keys, [key])
    {manager, _} = start_cluster(c, instance, opts)
    assert peer_call(c.peer_a, InstanceManager, :owner_node, [manager, key]) == c.node_b
    ref = if via == :pid, do: manager, else: instance
    assert {:ok, address} = peer_call(c.peer_a, InstanceManager, :create, [ref, key, ClusterGuest])
    %{manager: ref, key: key, address: address}
  end

  def visited_guest(c, instance, via) do
    guest = remote_guest(c, instance, via)
    signal = ClusterGuest.visit()
    args = [guest.manager, guest.key, signal]
    assert {:ok, %{status: :committed, agent_revision: 1}} = peer_call(c.peer_a, InstanceManager, :call, args)
    assert {:ok, pid} = peer_call(c.peer_b, Jido, :resolve_agent, [instance, guest.address])
    Map.merge(guest, %{worker: pid, signal: signal})
  end

  def start_cluster(c, instance, opts, peers \\ [:peer_a, :peer_b]) do
    defaults = [
      name: instance,
      namespace: "park",
      members: [c.node_a, c.node_b],
      store: {Jido.Persistence.File, path: c.tmp_dir}
    ]

    child = {InstanceManager, Keyword.merge(defaults, opts)}
    assert {:ok, manager} = peer_call(c.peer_a, Supervisor, :start_child, [Jido.Supervisor, child])
    options = peer_call(c.peer_a, InstanceManager, :options, [manager])
    for peer <- peers, do: start_jido(Map.fetch!(c, peer), options)
    {manager, options}
  end

  def start_jido(peer, options) do
    assert {:ok, _} = peer_call(peer, Supervisor, :start_child, [Jido.Supervisor, {Jido, options}])
  end

  # A cast returns after admission, before the worker has to process it.
  def suspended(peer, pid, check) do
    assert :ok = peer_call(peer, :sys, :suspend, [pid])

    try do
      check.()
    after
      assert :ok = peer_call(peer, :sys, :resume, [pid])
    end
  end

  def lose_owner(%{peer_a: a, peer_b: b, node_a: na, node_b: nb, manager: manager}) do
    :ok = :peer.cast(b, :erlang, :halt, [0])
    peer_eventually(fn -> peer_call(a, InstanceManager, :topology, [manager]) == {:ok, 2, [na]} end)
    assert {:ok, %{evicted: [^nb], owners: %{^na => 1}}} = peer_call(a, InstanceManager, :stats, [manager])
  end

  def disconnected(c, check) do
    %{peer_a: a, peer_b: b, node_a: na, node_b: nb} = c
    cookie = peer_call(b, Node, :get_cookie, [])

    try do
      assert peer_call(a, Node, :set_cookie, [nb, :blocked_from_a])
      assert peer_call(b, Node, :set_cookie, [na, :blocked_from_b])
      assert peer_call(b, Node, :disconnect, [na]) == true
      peer_eventually(fn -> nb not in peer_call(a, Node, :list, []) end)
      check.()
    after
      assert peer_call(a, Node, :set_cookie, [nb, cookie])
      assert peer_call(b, Node, :set_cookie, [na, cookie])
      peer_eventually(fn -> peer_call(a, Node, :connect, [nb]) == true end)
    end
  end
end
