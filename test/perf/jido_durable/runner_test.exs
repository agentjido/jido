Code.require_file("../support/script_runner.exs", __DIR__)
Code.require_file("../support/result.exs", __DIR__)

defmodule Jido.Durable.Perf.RunnerTest do
  use ExUnit.Case, async: false

  @moduletag :bench

  alias Jido.Test.Perf.{Catalog, Result, ScriptRunner}

  @tag timeout: 125_000
  test "the default benchmark checks each Action, the final result and Signal retries without a database" do
    entry = Catalog.entry!("jido.durable.local")
    report = ScriptRunner.run!(entry["evidence"], Path.expand("tmp/perf/smoke/durable_local.json"))
    assert Result.validate(report) == []
    assert report["failures"] == 0
    assert byte_size(report["source_at_start"]["sha256"]) == 64
    assert report["settings"]["postgres"] == false
    cases = Map.new(report["cases"], &{&1["id"], &1})

    for mode <- ~w(exec ets), steps <- [3, 10] do
      row = Map.fetch!(cases, "#{mode}/chain/#{steps}")
      assert row["completed"] == report["metadata"]["sample_count"]
      assert row["actions"] == row["completed"] * steps
      assert row["failed_ids"] == []
      assert row["latency_us"]["p99"] >= row["latency_us"]["p50"]
      assert row["sql_calls"] == 0
      assert row["written_bytes"] > 0 == (mode == "ets")
    end

    for mode <- ~w(exec ets), shape <- ~w(wide map) do
      row = Map.fetch!(cases, "#{mode}/#{shape}/8")
      assert row["actions"] == 8 * row["completed"]
      assert Enum.sum(Map.values(row["overlap_counts"])) == row["completed"]
      assert row["peak_actions"] in 1..8
    end

    assert %{"duplicate_inert" => true, "conflict_rejected" => true} = cases["ets/wait/10"]
  end
end
