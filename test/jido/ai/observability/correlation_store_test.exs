defmodule Jido.AI.Observability.CorrelationStoreTest do
  use Covenant.Case, component: "jido.ai.observability", async: false

  @moduletag obligation: [
               "jido.ai.observability.I1",
               "jido.ai.observability.I4",
               "jido.ai.observability.I5"
             ]

  import Jido.Test.Eventually

  alias Jido.Telemetry.AI.CorrelationStore

  defmodule CleanupProbe do
    def expire(key, {owner, value}) do
      send(owner, {:expired_correlation, key, value})
      :ok
    end

    def try_late_write(key, {owner, table}) do
      writer = Task.async(fn -> CorrelationStore.put_new(table, {:late, key}, :span, []) end)
      send(owner, {:late_write, key, Task.await(writer)})
    end

    def fail(_key, _value), do: raise("cleanup failed")
  end

  test "the host child owns the AI telemetry handlers" do
    ai = Jido.Telemetry.AI
    handler = "jido-ai-runtime-telemetry"
    assert Enum.any?(:telemetry.list_handlers([]), &(&1.id == handler))

    on_exit(fn ->
      if is_nil(Process.whereis(CorrelationStore)), do: Supervisor.restart_child(Jido.Test.Host, ai)
    end)

    assert :ok = Supervisor.terminate_child(Jido.Test.Host, ai)
    refute Enum.any?(:telemetry.list_handlers([]), &(&1.id == handler))
    assert {:ok, _pid} = Supervisor.restart_child(Jido.Test.Host, ai)
    assert Enum.any?(:telemetry.list_handlers([]), &(&1.id == handler))
  end

  test "a writer holding the old table cannot register a span during cleanup or after restart" do
    key = unique_key(:shutdown)
    table = CorrelationStore.table()
    assert CorrelationStore.put_new(key, {self(), table}, on_expire: {CleanupProbe, :try_late_write})

    assert :ok = Supervisor.terminate_child(Jido.Test.Host, Jido.Telemetry.AI)
    assert {:ok, _pid} = Supervisor.restart_child(Jido.Test.Host, Jido.Telemetry.AI)

    assert_received {:late_write, ^key, false}
    refute CorrelationStore.put_new(table, key, :stale, [])
    assert CorrelationStore.put_new(key, :fresh)
    assert :fresh = CorrelationStore.take(key)
  end

  test "a kill detaches handlers before the supervised store can restart" do
    handler = "jido-ai-runtime-telemetry"
    event = [:jido, :action, :start]
    original = Process.whereis(CorrelationStore)
    assert :ok = :sys.suspend(Jido.Test.Host)

    try do
      Process.exit(original, :kill)
      assert_eventually(Enum.all?(:telemetry.list_handlers(event), &(&1.id != handler)))
    after
      assert :ok = :sys.resume(Jido.Test.Host)
    end

    assert_eventually(
      Process.whereis(CorrelationStore) != original and
        Enum.count(:telemetry.list_handlers(event), &(&1.id == handler)) == 1
    )
  end

  test "put, get, and take use a keyed active record" do
    key = unique_key(:active)

    assert :ok = CorrelationStore.put(key, %{status: :active})
    assert %{status: :active} = CorrelationStore.get(key)
    assert %{status: :active} = CorrelationStore.take(key)
    assert is_nil(CorrelationStore.get(key))
    assert is_nil(CorrelationStore.take(key))
  end

  test "put_new permits one concurrent owner" do
    key = unique_key(:put_new)

    results =
      1..32
      |> Task.async_stream(
        fn value -> {value, CorrelationStore.put_new(key, value)} end,
        max_concurrency: 32,
        ordered: false
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert [{winner, true}] = Enum.filter(results, &elem(&1, 1))
    assert winner == CorrelationStore.take(key)
  end

  test "prune_stale removes records, runs cleanup, and emits a bounded event" do
    key = unique_key(:stale)
    handler_id = "jido-ai-correlation-cleanup-#{System.unique_integer([:positive])}"

    assert :ok =
             :telemetry.attach(
               handler_id,
               [:jido, :ai, :telemetry, :correlation, :cleanup],
               fn event, measurements, metadata, owner ->
                 send(owner, {:telemetry, event, measurements, metadata})
               end,
               self()
             )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    assert CorrelationStore.put_new(key, {self(), :value}, on_expire: {CleanupProbe, :expire})

    assert CorrelationStore.prune_stale(0) >= 1
    assert is_nil(CorrelationStore.get(key))
    assert_receive {:expired_correlation, ^key, :value}

    assert_receive {:telemetry, [:jido, :ai, :telemetry, :correlation, :cleanup], %{expired: expired, size: size}, %{}}

    assert expired >= 1
    assert is_integer(size) and size >= 0
  end

  test "cleanup failures do not affect the runtime" do
    key = unique_key(:cleanup_failure)

    assert CorrelationStore.put_new(key, :value, on_expire: {CleanupProbe, :fail})
    assert CorrelationStore.prune_stale(0) >= 1
    assert is_nil(CorrelationStore.get(key))
  end

  defp unique_key(label) do
    {:test, label, System.unique_integer([:positive])}
  end
end
