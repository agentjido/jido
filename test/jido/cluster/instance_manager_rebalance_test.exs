defmodule Jido.Cluster.InstanceManagerRebalanceTest do
  use ExUnit.Case, async: true
  use Covenant.Case, component: "jido.instance", async: true

  alias Jido.Cluster.InstanceManager
  alias Jido.Test.ClusterGuest

  @moduletag :tmp_dir
  @moduletag obligation: "jido.instance.I18"

  @ghost :"ghost@127.0.0.1"
  @stranger :"stranger@127.0.0.1"

  defp spec(c, name, rebalance) do
    [
      name: Module.concat(__MODULE__, name),
      namespace: "test/keyed/rebalance",
      keys: ["guest"],
      members: [node()],
      store: {Jido.Persistence.File, path: c.tmp_dir},
      rebalance: rebalance
    ]
  end

  test "rebalance options are validated at authority start", c do
    Process.flag(:trap_exit, true)

    for bad <- [:yes, [candidates: "ghost"], [candidates: [@ghost], cooldown: 0], [cooldown: 10], [{:candidates}]] do
      assert {:error, {:invalid_option, :rebalance}} = InstanceManager.start_link(spec(c, Bad, bad))
    end
  end

  test "only a connected candidate waits to join, and a refused join keeps the topology and keys", c do
    opts = spec(c, Queue, candidates: [@ghost], cooldown: 50)
    manager = start_supervised!({InstanceManager, opts}, id: :manager)
    start_supervised!({Jido, InstanceManager.options(manager)}, id: :jido)
    assert {:ok, _} = InstanceManager.create(manager, "guest", ClusterGuest)
    assert {:ok, %{joining: []}} = InstanceManager.stats(manager)

    send(manager, {:nodeup, @stranger, []})
    send(manager, {:nodeup, @ghost, []})
    send(manager, {:nodeup, node(), []})
    assert {:ok, %{joining: [@ghost]}} = InstanceManager.stats(manager)

    # The ghost never runs the instance, so every attempt is refused and
    # retried, one attempt per cooldown.
    :erlang.trace(manager, true, [:procs])
    Process.sleep(320)
    :erlang.trace(manager, false, [:procs])
    attempts = Enum.count(Stream.repeatedly(fn -> receive_spawn() end) |> Enum.take_while(& &1))
    assert attempts in 2..8
    assert {:ok, 1, [only]} = InstanceManager.topology(manager)
    assert only == node()
    assert {:ok, %{joining: [@ghost], pending: false}} = InstanceManager.stats(manager)
    assert {:ok, %{agent_revision: 1}} = InstanceManager.call(manager, "guest", visit())

    send(manager, {:nodedown, @ghost, []})
    assert {:ok, %{joining: []}} = InstanceManager.stats(manager)
  end

  test "a candidate function selects nodes and a failing function selects none", c do
    pick = start_supervised!({InstanceManager, spec(c, Pick, candidates: &(&1 == @ghost))}, id: :pick)
    send(pick, {:nodeup, @stranger, []})
    send(pick, {:nodeup, @ghost, []})
    assert {:ok, %{joining: [@ghost]}} = InstanceManager.stats(pick)

    broken = start_supervised!({InstanceManager, spec(c, Broken, candidates: fn _ -> raise "no" end)}, id: :broken)
    send(broken, {:nodeup, @ghost, []})
    assert {:ok, %{joining: []}} = InstanceManager.stats(broken)

    plain = start_supervised!({InstanceManager, Keyword.delete(spec(c, Plain, nil), :rebalance)}, id: :plain)
    send(plain, {:nodeup, @ghost, []})
    assert {:ok, %{joining: []}} = InstanceManager.stats(plain)
  end

  defp receive_spawn do
    receive do
      {:trace, _, :spawn, _, _} -> true
      {:trace, _, _, _} -> receive_spawn()
      {:trace, _, _, _, _} -> receive_spawn()
    after
      0 -> false
    end
  end

  defp visit, do: Jido.Signal.new!("park.visit", %{}, source: "/gate")
end
