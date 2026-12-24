Code.require_file("remote_executor.ex", __DIR__)
Code.require_file("example.ex", __DIR__)
Code.require_file("support/attempts.ex", __DIR__)
Code.require_file("../support/peer_hosts.exs", __DIR__)

defmodule Jido.Examples.DistributedAgents.DistributedFlowTest do
  use Jido.Test.AgentServer.PeerCase, async: false
  @moduletag :integration
  @moduletag :example
  @moduletag peer_count: 3

  alias Jido.Examples.DistributedAgents.{DistributedFlow, PeerHosts}
  alias DistributedFlow.Attempts
  @runner __MODULE__.Runner

  setup c do
    [{a, _}, {b, _}, {third, node_c}] = c.peers
    sources = Enum.map(~w(remote_executor.ex example.ex support/attempts.ex), &Path.expand(&1, __DIR__))
    PeerHosts.load([a, b, third], sources)
    assert {:ok, _} = peer_call(a, Supervisor, :start_child, [Jido.Supervisor, {Runic.Runner, name: @runner}])
    assert {:ok, observer} = peer_call(a, Attempts, :start, [])

    for {peer, _} <- c.peers do
      hold = if peer == b or (peer == third and c[:hold_fallback] == true), do: c[:hold]
      assert :ok = peer_call(peer, Attempts, :attach, [observer, hold])
    end

    %{peer_c: third, node_c: node_c, observer: observer}
  end

  test "A joins results from B and C", c do
    assert {:ok, %{sum: 34, left: %{value: 12, on: left}, right: %{value: 22, on: right}, on: host}} = run(c)
    assert [host, left, right] == Enum.map([c.node_a, c.node_b, c.node_c], &Atom.to_string/1)
    assert starts(c, "first") == [c.node_a]
    assert starts(c, "left") == [c.node_b]
    assert starts(c, "right") == [c.node_c]
    assert starts(c, "join") == [c.node_a]
    assert_clean(c)
  end

  @tag hold: {"left", :start}
  test "without retry a killed worker leaves an uncertain result and no join", c do
    pending = Task.async(fn -> run(c, retry_on_loss: false) end)
    kill_worker(c, c.peer_b, c.node_b)
    assert_uncertain(c, pending, [c.node_b])
  end

  @tag hold: {"left", :start}
  test "killing the left worker retries only its branch on C", c do
    pending = Task.async(fn -> run(c) end)
    kill_worker(c, c.peer_b, c.node_b)
    assert_recovered(c, pending)
  end

  @tag hold: {"left", :stop}
  test "losing B after the Action computes its result retries only the missing branch", c do
    pending = Task.async(fn -> run(c) end)
    wait_for_branches(c, c.node_b)
    :ok = PeerHosts.kill(c.peer_b)
    assert_recovered(c, pending)
  end

  @tag hold: {"left", :start}, hold_fallback: true
  test "a second worker loss exhausts the one allowed retry", c do
    pending = Task.async(fn -> run(c) end)
    kill_worker(c, c.peer_b, c.node_b)
    kill_worker(c, c.peer_c, c.node_c)
    assert_uncertain(c, pending, [c.node_b, c.node_c])
  end

  defp assert_uncertain(c, pending, attempts) do
    assert {:error, %Jido.Error.ExecutionError{details: %{outcome: :uncertain, reason: :killed}}} =
             Task.await(pending, 20_000)

    assert starts(c, "first") == [c.node_a]
    assert starts(c, "left") == attempts
    assert starts(c, "right") == [c.node_c]
    assert starts(c, "join") == []
    assert_clean(c)
  end

  defp assert_recovered(c, pending) do
    replacement = Atom.to_string(c.node_c)

    assert {:ok, %{sum: 34, left: %{value: 12, on: ^replacement}, right: %{value: 22, on: ^replacement}}} =
             Task.await(pending, 20_000)

    assert starts(c, "first") == [c.node_a]
    assert starts(c, "left") == [c.node_b, c.node_c]
    assert starts(c, "right") == [c.node_c]
    assert starts(c, "join") == [c.node_a]
    assert_clean(c)
  end

  defp assert_clean(c) do
    peer_eventually(fn -> peer_call(c.peer_a, Runic.Runner, :list_workflows, [@runner]) == [] end)

    for {peer, _} <- c.peers, Process.alive?(peer) do
      peer_eventually(fn -> peer_call(peer, Task.Supervisor, :children, [Jido.Exec.TaskSupervisor]) == [] end)
      assert :ok = peer_call(peer, :telemetry, :detach, [Attempts])
    end

    :ok = peer_call(c.peer_a, Agent, :stop, [c.observer])
  end

  defp kill_worker(c, peer, host) do
    worker = wait_for_branches(c, host)
    assert true = peer_call(peer, Process, :exit, [worker, :kill])
  end

  defp wait_for_branches(c, host) do
    {_, phase} = c.hold

    peer_eventually(
      fn ->
        events = peer_call(c.peer_a, Attempts, :events, [c.observer])

        if Enum.any?(events, &match?({:stop, "right", _}, &1)) do
          Enum.find_value(events, fn
            {^phase, "left", pid} when node(pid) == host -> pid
            _ -> nil
          end)
        end
      end,
      timeout: 5_000
    )
  end

  defp starts(c, name) do
    for {:start, ^name, pid} <- peer_call(c.peer_a, Attempts, :events, [c.observer]), do: node(pid)
  end

  defp run(c, opts \\ []) do
    peer_call(c.peer_a, DistributedFlow, :run, [@runner, %{value: 1}, c.node_b, c.node_c, opts], 20_000)
  end
end
