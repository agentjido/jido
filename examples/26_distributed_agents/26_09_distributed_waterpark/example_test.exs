Code.require_file("example.ex", __DIR__)
Code.require_file("../support/mnesia_hosts.exs", __DIR__)
Code.require_file("../support/approval_desk.ex", __DIR__)
Code.require_file("../support/turn_start_gate.ex", __DIR__)
Code.require_file("../support/persistence_gate.ex", __DIR__)
Code.require_file("../support/peer_hosts.exs", __DIR__)

defmodule Jido.Examples.DistributedAgents.DistributedWaterparkTest do
  use Jido.Test.AgentServer.PeerCase, async: false
  @moduletag :integration
  @moduletag :example
  @moduletag :tmp_dir
  @moduletag timeout: 300_000

  alias Jido.Examples.DistributedAgents.{
    ApprovalDesk,
    MnesiaHosts,
    PeerHosts,
    PersistenceGate,
    TurnStartGate,
    Waterpark
  }

  alias Jido.Instance.Mesh
  @instance __MODULE__.Park

  @tag peer_count: 3
  test "fixed home routes all 300 visits but leaves every guest on A", c do
    guests = Waterpark.guests(100)
    PeerHosts.load(Enum.map(c.peers, &elem(&1, 0)), [Path.expand("example.ex", __DIR__)])
    store = disk_store(c)
    home = {c.node_a, "first"}
    assert :ok = peer_call(c.peer_a, Jido, :change_cluster_home, [store, "waterpark", :not_found, home])

    for {peer, _} <- c.peers do
      PeerHosts.start(peer,
        name: @instance,
        namespace: "waterpark",
        persistence: store,
        cluster: [home: c.node_a, generation: "first"]
      )
    end

    for guest <- guests do
      assert {:ok, ^guest} = peer_call(c.peer_a, Jido, :create_agent, [@instance, guest, Waterpark])
    end

    workers = visits(c.peers, guests, 0)
    assert MapSet.new(Map.values(workers), &node/1) == MapSet.new([c.node_a])
  end

  @tag peer_count: 4
  test "100 guests keep their visits and only displaced guests change workers", c do
    {original, [fourth]} = Enum.split(c.peers, 3)
    guests = Waterpark.guests(100)
    PeerHosts.load(Enum.map(c.peers, &elem(&1, 0)), [Path.expand("example.ex", __DIR__)])
    [version] = Enum.uniq(for {peer, _} <- c.peers, do: peer_call(peer, Application, :spec, [:jido, :vsn]))
    assert is_list(version)
    mesh = start_park(c, original, guests)
    before_join = visits(original, guests, 0)
    assert MapSet.new(Map.values(before_join), &node/1) == MapSet.new(original, &elem(&1, 1))
    PeerHosts.start(elem(fourth, 0), peer_call(c.peer_a, Mesh, :options, [mesh]))
    assert {:ok, joined} = change(c, mesh, 1, c.peers)
    assert joined != []
    assert {:error, :conflict} = change(c, mesh, 1, original)
    after_join = visits([fourth | original], guests, 3)
    assert MapSet.new(joined) == changed(before_join, after_join)
    assert Enum.all?(joined, &(node(after_join[&1]) == elem(fourth, 1)))

    survivors = List.delete_at(c.peers, 1)
    assert {:ok, moved} = change(c, mesh, 2, survivors)
    assert moved != []
    assert Enum.all?(moved, &(node(after_join[&1]) == c.node_b))

    for guest <- moved do
      assert {:error, :not_found} = peer_call(c.peer_b, Jido, :resolve_agent, [@instance, guest])
    end

    :peer.stop(c.peer_b)
    final = visits(survivors, guests, 7)
    assert MapSet.new(moved) == changed(after_join, final)

    for {guest, pid} <- final do
      peer = peer_for(survivors, node(pid))
      assert {:ok, host, _} = peer_call(peer, Mesh, :owner, [mesh, guest])
      assert host == node(pid)
      assert peer_call(peer, Jido.AgentServer, :snapshot, [pid]).agent.state.visits == 10
    end
  end

  @tag peer_count: 3
  test "the park recovers B's guests and a waiting approval after a hard kill", c do
    PeerHosts.load(
      Enum.map(c.peers, &elem(&1, 0)),
      Enum.map(~w(example.ex ../support/approval_desk.ex), &Path.expand(&1, __DIR__))
    )

    guests = Waterpark.guests(100)
    [desk | _] = guests_on_b(c)
    mesh = start_park(c, c.peers, [desk | guests], desk: desk, failover: :automatic)
    before_crash = visits(c.peers, guests, 0)
    lost = for {guest, pid} <- before_crash, node(pid) == c.node_b, into: MapSet.new(), do: guest
    assert MapSet.size(lost) > 0
    assert {:ok, host, 1} = peer_call(c.peer_a, Mesh, :owner, [mesh, desk])
    assert host == c.node_b

    assert {:ok, %{status: :waiting, turn_id: id}} =
             peer_call(c.peer_a, Jido, :call, [@instance, desk, ApprovalDesk.request("pass"), [result_handoff: true]])

    :ok = PeerHosts.kill(c.peer_b)
    survivors = List.delete_at(c.peers, 1)
    await_survivors(c, mesh, survivors)
    after_crash = visits(survivors, guests, 3)
    assert changed(before_crash, after_crash) == lost

    for {guest, pid} <- after_crash do
      peer = peer_for(survivors, node(pid))
      assert {:ok, owner, epoch} = peer_call(peer, Mesh, :owner, [mesh, guest])
      assert owner == node(pid)
      assert epoch == if(guest in lost, do: 2, else: 1)
      assert peer_call(peer, Jido.AgentServer, :snapshot, [pid]).agent.state.visits == 5
    end

    assert {:ok, %{status: :committed, turn_id: ^id}} =
             peer_call(c.peer_a, Jido, :call, [@instance, desk, ApprovalDesk.approve("pass")])

    assert {:ok, %{turn_id: ^id}} = peer_call(c.peer_a, Jido, :turn_result, [@instance, desk, id])
  end

  test "a crash after commit leaves a readable result and does not repeat the visit", c do
    {mesh, guest} = automatic_pair(c)
    id = "visit-before-crash"
    signal = Jido.Signal.new!("waterpark.enter", %{}, source: "/gates")
    assert :ok = peer_call(c.peer_b, TurnStartGate, :attach_terminal, [@instance, guest, id])

    pending =
      Task.async(fn ->
        peer_call(c.peer_a, Jido, :call, [@instance, guest, signal, [turn_id: id, result_handoff: true]])
      end)

    peer_eventually(fn -> peer_call(c.peer_b, Process, :whereis, [TurnStartGate]) end, timeout: 4_000)
    :ok = PeerHosts.kill(c.peer_b)
    assert {:error, {:cluster_outcome_unknown, :noconnection}} = Task.await(pending)
    await_survivors(c, mesh, [hd(c.peers)])

    assert {:ok, %{turn_id: ^id, status: :committed, agent_revision: 1}} =
             peer_call(c.peer_a, Jido, :turn_result, [@instance, guest, id])

    assert :ok = peer_call(c.peer_a, Jido, :acknowledge_turn_result, [@instance, guest, id])
    assert {:ok, %{agent_revision: 2}} = peer_call(c.peer_a, Waterpark, :visit, [@instance, guest])
    assert {:ok, pid} = peer_call(c.peer_a, Jido, :resolve_agent, [@instance, guest])
    assert peer_call(c.peer_a, Jido.AgentServer, :snapshot, [pid]).agent.state.visits == 2
  end

  test "automatic failover revokes a live isolated worker even after it reconnects", c do
    {mesh, guest} = automatic_pair(c)
    assert {:ok, %{agent_revision: 1}} = peer_call(c.peer_a, Waterpark, :visit, [@instance, guest])
    assert {:ok, old} = peer_call(c.peer_b, Jido, :resolve_agent, [@instance, guest])
    profile = peer_call(c.peer_b, Mesh, :options, [mesh])[:persistence]
    key = Jido.Persistence.agent_key(guest)
    assert {:ok, value, token} = peer_call(c.peer_b, Jido.Persistence.Store, :read, [profile, key])
    cookie = PeerHosts.disconnect(c)

    try do
      await_survivors(c, mesh, [hd(c.peers)])
      assert {:error, :cluster_unavailable} = peer_call(c.peer_b, Waterpark, :visit, [@instance, guest])
      assert {:ok, current} = peer_call(c.peer_a, Jido, :activate_agent, [@instance, guest])
      assert peer_call(c.peer_a, Jido.AgentServer, :snapshot, [current]).agent.state.visits == 1
    after
      PeerHosts.reconnect(c, cookie)
    end

    assert peer_call(c.peer_b, Process, :alive?, [old])
    signal = Jido.Signal.new!("waterpark.enter", %{}, source: "/gates")
    assert {:error, :cluster_unavailable} = peer_call(c.peer_b, Jido.AgentServer, :call, [old, signal])

    assert {:error, {:rejected, :cluster_not_home}} =
             peer_call(c.peer_b, Jido.Persistence.Store, :compare_and_swap, [profile, key, token, value])

    assert {:error, {:rejected, :cluster_not_home}} =
             peer_call(c.peer_b, Jido.Persistence.Store, :delete, [profile, key])

    assert {:error, :conflict} = change(c, mesh, 1, c.peers)
    assert {:error, :evicted_member} = change(c, mesh, 2, c.peers)
    assert {:ok, %{agent_revision: 2}} = peer_call(c.peer_b, Waterpark, :visit, [@instance, guest])
    assert {:ok, owner, 2} = peer_call(c.peer_b, Mesh, :owner, [mesh, guest])
    assert owner == c.node_a
  end

  test "a write already in progress on B cannot commit after failover, even at the same revision", c do
    {mesh, guest} = automatic_pair(c)
    PeerHosts.load([c.peer_b], [Path.expand("../support/persistence_gate.ex", __DIR__)])
    assert {:ok, %{agent_revision: 1}} = peer_call(c.peer_b, Waterpark, :visit, [@instance, guest])
    profile = peer_call(c.peer_b, Mesh, :options, [mesh])[:persistence]
    key = Jido.Persistence.agent_key(guest)
    assert {:ok, saved, _} = peer_call(c.peer_b, Jido.Persistence.Store, :read, [profile, key])
    assert :ok = peer_call(c.peer_b, PersistenceGate, :attach, [guest.id])
    pending = Task.async(fn -> peer_call(c.peer_b, Waterpark, :visit, [@instance, guest]) end)
    writer = peer_eventually(fn -> peer_call(c.peer_b, Process, :whereis, [PersistenceGate]) end, timeout: 4_000)
    cookie = PeerHosts.disconnect(c)

    try do
      await_survivors(c, mesh, [hd(c.peers)])
    after
      PeerHosts.reconnect(c, cookie)
      assert :ok = peer_call(c.peer_b, PersistenceGate, :release, [writer])
    end

    assert {:error, {:cluster_outcome_unknown, _}} = Task.await(pending)
    assert {:ok, ^saved, _} = peer_call(c.peer_a, Jido.Persistence.Store, :read, [profile, key])
    assert {:ok, %{agent_revision: 2}} = peer_call(c.peer_a, Waterpark, :visit, [@instance, guest])
    assert {:ok, current} = peer_call(c.peer_a, Jido, :resolve_agent, [@instance, guest])
    assert peer_call(c.peer_a, Jido.AgentServer, :snapshot, [current]).agent.state.visits == 2
  end

  test "losing the sole authority stops the surviving owner", c do
    {mesh, guest} = automatic_pair(c)
    assert {:ok, %{agent_revision: 1}} = peer_call(c.peer_b, Waterpark, :visit, [@instance, guest])
    :ok = PeerHosts.kill(c.peer_a)
    assert {:error, :cluster_unavailable} = peer_call(c.peer_b, Mesh, :topology, [mesh])
    assert {:error, :cluster_unavailable} = peer_call(c.peer_b, Waterpark, :visit, [@instance, guest])
  end

  test "manual mode keeps the old owner during a partition and rejects stale writes after handoff", c do
    guests = Waterpark.guests(32)
    PeerHosts.load([c.peer_a, c.peer_b], [Path.expand("example.ex", __DIR__)])
    mesh = start_park(c, c.peers, guests)

    guest =
      Enum.find(guests, fn address ->
        match?({:ok, host, _} when host == c.node_b, peer_call(c.peer_a, Mesh, :owner, [mesh, address]))
      end)

    assert {:ok, %{agent_revision: 1}} = peer_call(c.peer_a, Waterpark, :visit, [@instance, guest])
    assert {:error, :cluster_not_home} = peer_call(c.peer_a, Jido, :activate_agent, [@instance, guest])
    signal = Jido.Signal.new!("waterpark.enter", %{}, source: "/gates")
    assert :ok = peer_call(c.peer_b, Jido, :cast, [@instance, guest, signal])
    {:ok, worker} = peer_call(c.peer_b, Jido, :resolve_agent, [@instance, guest])
    peer_eventually(fn -> peer_call(c.peer_b, Jido.AgentServer, :snapshot, [worker]).agent.state.visits == 2 end)
    profile = peer_call(c.peer_b, Mesh, :options, [mesh])[:persistence]
    key = Jido.Persistence.agent_key(guest)
    assert {:ok, value, token} = peer_call(c.peer_b, Jido.Persistence.Store, :read, [profile, key])
    cookie = PeerHosts.disconnect(c)

    try do
      assert {:error, :cluster_unavailable} = peer_call(c.peer_b, Waterpark, :visit, [@instance, guest])
      assert {:error, :cluster_unavailable} = change(c, mesh, 1, [hd(c.peers)])
      assert {:ok, 1, _} = peer_call(c.peer_a, Mesh, :topology, [mesh])
    after
      PeerHosts.reconnect(c, cookie)
    end

    assert {:ok, _} = change(c, mesh, 1, [hd(c.peers)])

    assert {:error, {:rejected, :cluster_not_home}} =
             peer_call(c.peer_b, Jido.Persistence.Store, :compare_and_swap, [profile, key, token, value])

    assert {:ok, _, fresh} = peer_call(c.peer_a, Jido.Persistence.Store, :read, [profile, key])
    refute token == fresh
    assert {:ok, _} = change(c, mesh, 2, c.peers)

    assert {:error, :conflict} =
             peer_call(c.peer_b, Jido.Persistence.Store, :compare_and_swap, [profile, key, token, value])

    assert {:ok, %{agent_revision: 3}} = peer_call(c.peer_a, Waterpark, :visit, [@instance, guest])
  end

  test "an admitted visit blocks a move, but a waiting approval resumes on its new node", c do
    PeerHosts.load(
      [c.peer_a, c.peer_b],
      Enum.map(~w(example.ex ../support/turn_start_gate.ex ../support/approval_desk.ex), &Path.expand(&1, __DIR__))
    )

    [guest, desk | _] = guests_on_b(c)
    mesh = start_park(c, c.peers, [guest, desk], desk: desk)
    signal = Jido.Signal.new!("waterpark.enter", %{}, source: "/gates")
    assert :ok = peer_call(c.peer_b, TurnStartGate, :attach, [signal.id])
    request = Task.async(fn -> peer_call(c.peer_a, Jido, :call, [@instance, guest, signal]) end)
    worker = peer_eventually(fn -> peer_call(c.peer_b, Process, :whereis, [TurnStartGate]) end, timeout: 4_000)

    try do
      assert {:error, :cluster_busy} = change(c, mesh, 1, [hd(c.peers)])
    after
      :ok = peer_call(c.peer_b, TurnStartGate, :release, [worker])
    end

    assert {:ok, %{status: :committed}} = Task.await(request)

    assert {:ok, %{status: :waiting, turn_id: id}} =
             peer_call(c.peer_a, Jido, :call, [@instance, desk, ApprovalDesk.request("pass"), [result_handoff: true]])

    assert {:ok, _} = change(c, mesh, 1, [hd(c.peers)])

    assert {:ok, %{status: :committed, turn_id: ^id}} =
             peer_call(c.peer_b, Jido, :call, [@instance, desk, ApprovalDesk.approve("pass")])

    assert {:ok, %{turn_id: ^id}} = peer_call(c.peer_b, Jido, :turn_result, [@instance, desk, id])
    assert {:ok, %{agent_revision: 2}} = peer_call(c.peer_b, Waterpark, :visit, [@instance, guest])
  end

  defp disk_store(c) do
    assert :stopped = peer_call(c.peer_a, :mnesia, :stop, [])
    MnesiaHosts.open_disk(c.peer_a, c.node_a, c.tmp_dir, :guests)
  end

  defp guests_on_b(c) do
    members = Enum.map(c.peers, &elem(&1, 1))

    for guest <- Enum.drop(Waterpark.guests(200), 100),
        hd(Mesh.rank(guest.namespace, {guest.partition, guest.id}, members)) == c.node_b,
        do: guest
  end

  defp automatic_pair(c) do
    PeerHosts.load(
      [c.peer_a, c.peer_b],
      Enum.map(~w(example.ex ../support/turn_start_gate.ex), &Path.expand(&1, __DIR__))
    )

    [guest | _] = guests_on_b(c)
    {start_park(c, c.peers, [guest], failover: :automatic), guest}
  end

  defp await_survivors(c, mesh, peers) do
    expected = {:ok, 2, Enum.sort(Enum.map(peers, &elem(&1, 1)))}
    peer_eventually(fn -> peer_call(c.peer_a, Mesh, :topology, [mesh]) == expected end, interval: 50, timeout: 5_000)
  end

  defp start_park(c, peers, guests, opts \\ []) do
    desk = opts[:desk]
    failover = Keyword.get(opts, :failover, :manual)
    spec = Waterpark.authority(@instance, guests, Enum.map(peers, &elem(&1, 1)), disk_store(c), failover)
    assert {:ok, mesh} = peer_call(c.peer_a, Supervisor, :start_child, [Jido.Supervisor, spec])
    options = peer_call(c.peer_a, Mesh, :options, [mesh])
    for {peer, _} <- peers, do: PeerHosts.start(peer, options)

    for guest <- guests do
      assert {:ok, host, _} = peer_call(c.peer_a, Mesh, :owner, [mesh, guest])
      definition = if guest == desk, do: ApprovalDesk, else: Waterpark
      assert {:ok, ^guest} = peer_call(peer_for(peers, host), Jido, :create_agent, [@instance, guest, definition])
    end

    mesh
  end

  defp change(c, mesh, version, peers) do
    peer_call(c.peer_a, Mesh, :reconfigure, [mesh, version, Enum.map(peers, &elem(&1, 1))], 60_000)
  end

  defp peer_for(peers, host), do: Enum.find_value(peers, fn {peer, n} -> if n == host, do: peer end)

  defp changed(before, updated) do
    for {guest, old} <- before, old != updated[guest], into: MapSet.new(), do: guest
  end

  defp visits(peers, guests, offset) do
    for {{peer, _}, expected} <- Enum.with_index(peers, offset + 1), reduce: %{} do
      previous ->
        guests
        |> Task.async_stream(
          fn guest ->
            assert {:ok, %{status: :committed, agent_revision: revision}} =
                     peer_call(peer, Waterpark, :visit, [@instance, guest])

            assert revision == expected

            [pid] =
              for {p, n} <- peers,
                  {:ok, pid} <- [peer_call(p, Jido, :resolve_agent, [@instance, guest])],
                  node(pid) == n,
                  do: pid

            if previous != %{}, do: assert(previous[guest] == pid)
            {guest, pid}
          end,
          max_concurrency: 6,
          timeout: 30_000
        )
        |> Map.new(fn {:ok, pair} -> pair end)
    end
  end
end
