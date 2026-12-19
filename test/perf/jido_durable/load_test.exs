Code.require_file("load.exs", __DIR__)

defmodule Jido.Durable.Perf.LoadTest do
  use ExUnit.Case, async: true
  @moduletag :bench
  alias Jido.Test.Perf.Durable.Load

  test "scheduled latency includes time in the client queue and overload can drain after the phase ends" do
    # ID, due, offered, dispatched, finished, outcome. Times in microseconds.
    rows = [
      [2, 1_500_000, 1_510_000, 1_800_000, 2_600_000, :ok],
      [1, 0, 200, 300, 50_000, :ok],
      [3, 2_100_000, 2_105_000, 2_110_000, 2_300_000, :ok]
    ]

    stats = Load.stats(rows, [1, 1, 1])
    assert stats.latency_us == %{p50: 200_000, p95: 1_100_000, p99: 1_100_000}
    assert stats.backlog == [0, 1, 0]
    assert stats.drain_us == 600_000
    assert stats.completed == 3
    refute stats.passed
    refute stats.generator_limited
  end

  test "a stalled generator, a failed request or a drop cannot qualify as capacity" do
    ok = [1, 0, 200, 300, 50_000, :ok]
    assert Load.stats([ok], [1]).passed
    slow = Load.stats([[1, 0, 120_000, 120_001, 130_000, :ok]], [1])
    assert slow.generator_limited
    refute slow.passed

    for outcome <- [:dropped, :timeout, :busy, :incorrect_result] do
      result = Load.stats([ok, [2, 200_000, 200_010, nil, 200_010, outcome]], [1])
      refute result.passed
      assert result.failed_ids == [2]
    end

    refute Load.stats([], [1]).passed
  end

  test "SQL measurements count native payloads in each row and omit identity and update guards" do
    alias Jido.Test.Perf.Durable.Storage
    insert = ~s|INSERT INTO "jido_execution_facts" ("run_id","value","recovery") VALUES ($1,$2,$3),($4,$5,$6)|
    update = ~s|UPDATE "jido_executions" AS j0 SET "result" = $1, "revision" = $2 WHERE (j0."write_token" = $3)|
    params = ["a", %{"x" => 1}, "abc", "b", %{}, "def"]
    assert Storage.value_bytes(%{result: {:ok, %{command: :insert, num_rows: 2}}, query: insert, params: params}) == 15

    assert Storage.value_bytes(%{
             result: {:ok, %{command: :update, num_rows: 1}},
             query: update,
             params: [%{"n" => 2}, 7, "token"]
           }) == 7

    assert Storage.value_bytes(%{result: {:ok, %{command: :update, num_rows: 0}}, query: update, params: []}) == 0
  end

  test "the arrival schedule is reproducible across storage modes" do
    phases = [{5, 10}, {10, 30}, {5, 10}]
    times = Load.schedule(phases, 0)
    assert times == Load.schedule(phases, 0)
    assert times != Load.schedule(phases, 1)
    assert times == Enum.sort(times)
    assert hd(times) > 0 and List.last(times) < 20_000_000
  end

  test "a short probe is insufficient and one failed confirmation lowers the candidate rate" do
    alias Jido.Test.Perf.Durable.Capacity

    trial = fn kind, rate, repeat ->
      pass = rate <= 10 and not (kind == :confirm and rate == 10 and repeat == 2)
      %{id: {kind, rate, repeat}, passed: pass}
    end

    {rate, rows} = Capacity.search(trial)
    assert rate < 10 and rate > 0
    assert Enum.any?(rows, &(&1.id == {:confirm, 10, 2} and not &1.passed))
    assert Enum.map(Enum.take(rows, -3), & &1.id) == for(i <- 1..3, do: {:confirm, rate, i})
    assert {nil, _} = Capacity.search(fn _, _, _ -> %{passed: false} end)
  end
end
