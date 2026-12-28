defmodule Jido.Cluster.InstanceManagerRebalanceTest do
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

    for bad <- [
          :yes,
          [candidates: "ghost"],
          [candidates: [nil]],
          [candidates: [true]],
          [candidates: [@ghost, false]],
          [candidates: [@ghost | :bad]],
          [candidates: [@ghost], cooldown: 0],
          [cooldown: 10],
          [{:candidates}]
        ] do
      assert {:error, {:invalid_option, :rebalance}} = InstanceManager.start_link(spec(c, Bad, bad))
    end
  end

  test "only a connected candidate waits to join, and a refused join keeps the topology and keys", c do
    opts = spec(c, Queue, candidates: [@ghost], cooldown: 50)
    manager = start_supervised!({InstanceManager, opts}, id: :manager)
    start_supervised!({Jido, InstanceManager.options(manager)}, id: :jido)
    assert {:ok, _} = InstanceManager.create(manager, "guest", ClusterGuest)
    assert {:ok, %{joining: []}} = InstanceManager.stats(manager)

    :erlang.trace(manager, true, [:procs, :monotonic_timestamp])
    send(manager, {:nodeup, @stranger, []})
    send(manager, {:nodeup, @ghost, []})
    send(manager, {:nodeup, @ghost, []})
    send(manager, {:nodeup, node(), []})
    assert {:ok, %{joining: [@ghost]}} = InstanceManager.stats(manager)

    # Observe the actual retry interval. Allow two milliseconds for timer rounding.
    assert_receive {:trace_ts, ^manager, :spawn, _, _, first}, 2_000
    assert_receive {:trace_ts, ^manager, :spawn, _, _, second}, 2_000
    :erlang.trace(manager, false, [:procs])
    assert System.convert_time_unit(second - first, :native, :millisecond) >= 48
    assert {:ok, 1, [only]} = InstanceManager.topology(manager)
    assert only == node()
    assert {:ok, %{joining: [@ghost], pending: false}} = InstanceManager.stats(manager)
    assert {:ok, %{agent_revision: 1}} = InstanceManager.call(manager, "guest", ClusterGuest.visit())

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
end
