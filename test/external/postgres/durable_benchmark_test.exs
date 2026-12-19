Code.require_file("../../perf/support/child_process.exs", __DIR__)
Code.require_file("../../perf/support/result.exs", __DIR__)

defmodule Jido.Durable.Perf.PostgresTest do
  use ExUnit.Case, async: false
  @moduletag :service
  # The recovery profile starts twenty-one fresh VMs in sequence.
  @benchmark_timeout :timer.minutes(8)
  @moduletag timeout: @benchmark_timeout + 5_000

  alias Jido.Test.Perf.{ChildProcess, Result}

  test "the local PostgreSQL profile measures all three layouts and checks the stored results" do
    output = Path.expand("tmp/perf/smoke/durable_postgres.json")

    ChildProcess.mix!(
      [
        "run",
        "--no-compile",
        "--no-deps-check",
        "test/perf/jido_durable/run.exs",
        "--profile",
        "quick",
        "--postgres",
        "--recovery",
        "--output",
        output
      ],
      env: [{"ERL_FLAGS", "+S 4:4 +SDcpu 2 +SDio 1"}],
      timeout: @benchmark_timeout
    )

    report = output |> File.read!() |> JSON.decode!()
    assert Result.validate(report) == []
    assert report["failures"] == 0
    cases = Map.new(report["cases"], &{&1["id"], &1})

    for mode <- ~w(separate packed native), size <- [3, 10] do
      row = Map.fetch!(cases, "#{mode}/chain/#{size}")
      assert row["sql_calls"] > row["completed"]
      assert row["pool_wait_us"] >= 0
      assert row["written_bytes"] > row["completed"] * size * 128

      if mode == "packed" do
        # Two checkpoints per Action, six fixed inserts and two reads, including result/2.
        assert row["sql_calls"] == row["completed"] * (2 * size + 8)
      end
    end

    for mode <- ~w(separate packed native) do
      assert %{"duplicate_inert" => true, "conflict_rejected" => true} = cases["#{mode}/cold/10"]

      for kind <- ~w(steps map), stage <- ~w(before after) do
        row = Map.fetch!(cases, "#{mode}/crash/#{kind}/#{stage}")
        assert row["committed_effects"] == 3
        assert row["attempts"] == 3 + row["repeated_attempts"]
        if stage == "after", do: assert(row["repeated_attempts"] == 0)
        if kind == "steps" and stage == "before", do: assert(row["per_item"] == [1, 1, 2])
      end
    end
  end
end
