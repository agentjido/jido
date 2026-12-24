for file <-
      ~w(example.ex ../support/counter.ex ../support/approval_desk.ex ../support/peer_hosts.exs ../support/mnesia_hosts.exs) do
  Code.require_file(file, __DIR__)
end

defmodule Jido.Examples.DistributedAgents.RoundTripTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  @moduletag :integration
  @moduletag :example
  @moduletag :tmp_dir

  alias Jido.Agent.Address
  alias Jido.Examples.DistributedAgents.{ApprovalDesk, Counter, MnesiaHosts, PeerHosts, RoundTrip}

  @instance __MODULE__.Host
  @sources Enum.map(~w(example.ex ../support/counter.ex ../support/approval_desk.ex), &Path.expand(&1, __DIR__))

  setup c do
    PeerHosts.load([c.peer_a, c.peer_b], @sources)
    [version] = Enum.uniq(for peer <- [c.peer_a, c.peer_b], do: peer_call(peer, Application, :spec, [:jido, :vsn]))
    assert is_list(version)
    profile = MnesiaHosts.open(c, :round_trip_records)
    address = Address.new!(namespace: "examples/distribution/round-trip", id: "traveller")
    first = {c.node_a, "one"}
    assert :ok = peer_call(c.peer_b, RoundTrip, :move, [profile, address, :not_found, first])
    %{address: address, profile: profile, first: first, second: {c.node_b, "two"}, third: {c.node_a, "three"}}
  end

  test "the same address counts through A, B and A", c do
    start_pair(c, c.first)
    create(c, Counter)
    first = increment(c, c.peer_a, c.peer_a, 1)
    assert ^first = increment(c, c.peer_b, c.peer_a, 2)
    move(c, c.first, c.second)
    second = increment(c, c.peer_a, c.peer_b, 3)
    assert ^second = increment(c, c.peer_b, c.peer_b, 4)
    move(c, c.second, c.third)
    third = increment(c, c.peer_b, c.peer_a, 5)
    assert length(Enum.uniq([first, second, third])) == 3
    stop_pair(c)
  end

  test "both nodes keep serving other namespaces while the traveller is offline", c do
    neighbours =
      for {peer, name} <- [{c.peer_a, "west"}, {c.peer_b, "east"}] do
        instance = __MODULE__.Stationary
        address = Address.new!(namespace: "examples/distribution/" <> name, id: "stationary")
        PeerHosts.start(peer, name: instance, namespace: address.namespace, persistence: c.profile)
        assert {:ok, ^address} = peer_call(peer, Jido, :create_agent, [instance, address, Counter])
        assert {:ok, %{agent_activation_id: id}} = peer_call(peer, Jido, :call, [instance, address, Counter.add(1)])
        {peer, instance, address, id}
      end

    start_pair(c, c.first)
    create(c, Counter)
    increment(c, c.peer_b, c.peer_a, 1)

    for {from, to, caller, home, n} <- [
          {c.first, c.second, c.peer_a, c.peer_b, 2},
          {c.second, c.third, c.peer_b, c.peer_a, 3}
        ] do
      stop_pair(c)

      for {peer, instance, address, id} <- neighbours do
        assert {:ok, %{agent_activation_id: ^id, agent_revision: ^n}} =
                 peer_call(peer, Jido, :call, [instance, address, Counter.add(1)])
      end

      assert :ok = change(c, from, to)
      start_pair(c, to)
      increment(c, caller, home, n)
    end

    stop_pair(c)
    for {peer, instance, _, _} <- neighbours, do: PeerHosts.stop(peer, instance)
  end

  test "an approval waits on A, commits on B and remains readable on A", c do
    start_pair(c, c.first)
    create(c, ApprovalDesk)
    signal = ApprovalDesk.request(c.address.id)

    assert {:ok, %{status: :waiting, turn_id: "review"}} =
             peer_call(c.peer_b, Jido, :call, [@instance, c.address, signal, [turn_id: "review", result_handoff: true]])

    move(c, c.first, c.second)

    assert {:ok, %{status: :committed, turn_id: "review", agent_revision: 1}} =
             peer_call(c.peer_a, Jido, :call, [@instance, c.address, ApprovalDesk.approve(c.address.id)])

    move(c, c.second, c.third)

    assert {:ok, %{turn_id: "review", status: :committed, agent_revision: 1}} =
             peer_call(c.peer_b, Jido, :turn_result, [@instance, c.address, "review"])

    assert {:ok, pid} = peer_call(c.peer_a, Jido, :activate_agent, [@instance, c.address])
    assert peer_call(c.peer_a, Jido.AgentServer, :snapshot, [pid]).agent.state.approved_requests == [c.address.id]
    stop_pair(c)
  end

  test "returning to A cannot revive the first deployment", c do
    start_pair(c, c.first)
    create(c, Counter)
    move(c, c.first, c.second)
    stop_pair(c)
    assert {:error, :invalid_cluster_home} = change(c, c.second, c.first)
    assert :ok = change(c, c.second, c.third)
    stale = RoundTrip.options(@instance, c.address, c.profile, c.first)

    assert inspect(peer_call(c.peer_a, Supervisor, :start_child, [Jido.Supervisor, {Jido, stale}])) =~
             "cluster_home_mismatch"

    start_pair(c, c.third)
    increment(c, c.peer_b, c.peer_a, 1)
    stop_pair(c)
  end

  defp increment(c, caller, home, n) do
    assert {:ok, %{agent_revision: ^n, agent_activation_id: id, status: :committed}} =
             peer_call(caller, Jido, :call, [@instance, c.address, Counter.add(1)])

    assert {:ok, pid} = peer_call(home, Jido, :resolve_agent, [@instance, c.address])
    assert peer_call(home, Jido.AgentServer, :snapshot, [pid]).agent.state.count == n
    other = if home == c.peer_a, do: c.peer_b, else: c.peer_a
    assert {:error, :cluster_not_home} = peer_call(other, Jido, :activate_agent, [@instance, c.address])
    assert 0 == peer_call(other, Jido, :resident_agent_count, [@instance])
    id
  end

  defp create(c, module) do
    assert {:ok, _} = peer_call(c.peer_a, Jido, :create_agent, [@instance, c.address, module])
  end

  defp move(c, from, to) do
    stop_pair(c)
    assert :ok = change(c, from, to)
    start_pair(c, to)
  end

  defp change(c, from, to), do: peer_call(c.peer_b, RoundTrip, :move, [c.profile, c.address, from, to])

  defp stop_pair(c) do
    for peer <- [c.peer_a, c.peer_b], do: PeerHosts.stop(peer, @instance)
  end

  defp start_pair(c, record) do
    opts = RoundTrip.options(@instance, c.address, c.profile, record)
    for peer <- [c.peer_a, c.peer_b], do: PeerHosts.start(peer, opts)
  end
end
