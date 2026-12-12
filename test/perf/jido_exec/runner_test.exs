Code.require_file("../support/script_runner.exs", __DIR__)
Code.require_file("../support/result.exs", __DIR__)
Code.require_file("../support/flow_meter.exs", __DIR__)

defmodule Jido.Exec.Perf.RunnerTest do
  use ExUnit.Case, async: false

  @moduletag :bench

  alias Jido.Test.Perf.{Result, ScriptRunner}
  alias Jido.Test.Perf.Flow.Meter

  test "the meter counts confirmed bytes and preserves the prefix when a wait opens" do
    Meter.open()
    opts = [table: Meter]

    try do
      assert :ok = Meter.compare_and_swap("x:facts:index", :not_found, "abc", opts)
      assert {:error, :conflict} = Meter.compare_and_swap("x:facts:index", :not_found, "ignored", opts)
      assert :ok = Meter.compare_and_swap("x:facts:index", "abc", "abcd", opts)
      assert Meter.io_counts() == %{read_bytes: 0, writes: 2, written_bytes: 7, fact_index_bytes: 7}
      assert Meter.stored_bytes() == 4
      Meter.enter(1)
      Meter.reset_io()
      assert {:ok, "abcd"} = Meter.get("x:facts:index", opts)
      assert Meter.io_counts() == %{read_bytes: 4, writes: 0, written_bytes: 0, fact_index_bytes: 0}
      Meter.enter(1)
      assert_raise RuntimeError, ~r/repeated Action/, fn -> Meter.check_entries!([1]) end
      Meter.reset([])
      assert Meter.stored_bytes() == 0
      assert_raise RuntimeError, ~r/missing/, fn -> Meter.check_entries!([1]) end
    after
      Meter.close()
    end
  end

  test "growth uses the unrounded reduction ratio and requires every execution pair" do
    rows =
      for mode <- ~w(exec durable), shape <- ~w(chain wide), n <- [16, 32] do
        %{id: "#{mode}/#{shape}/#{n}", median: %{system_reductions: n * 10_000}}
      end

    assert Meter.growth_violations(rows, [16, 32]) == []
    [first, second | rest] = rows
    violation = %{from: first.id, to: second.id}
    above = put_in(second.median.system_reductions, 343_000)
    assert Meter.growth_violations([first, above | rest], [16, 32]) == [violation]
    assert Meter.growth_violations([first | rest], [16, 32]) == [violation]
  end

  # Remove this exception when the minimum Runic version includes PR 56.
  if Application.spec(:runic, :vsn) == ~c"0.1.0-alpha.13" and
       not (Code.ensure_loaded?(Runic.Workflow) and function_exported?(Runic.Workflow, :prepare_one, 1)) do
    @tag skip: "Runic alpha.13 lacks single-activation preparation"
  end

  @tag timeout: 305_000
  test "the stress profile meets the reductions target at all 16 doublings" do
    output = Path.expand("tmp/perf/smoke/flow_cost_stress.json")

    Jido.Test.Perf.ChildProcess.mix!(
      [
        "run",
        "--no-compile",
        "--no-deps-check",
        "test/perf/jido_exec/flow_cost.exs",
        "--profile",
        "stress",
        "--check-growth",
        "--output",
        output
      ],
      timeout: 300_000,
      env: [{"ERL_FLAGS", "+S 4:4 +SDcpu 2 +SDio 1"}]
    )

    report = output |> File.read!() |> JSON.decode!()
    assert report["growth_check"] == %{"enforced" => true, "limit" => 1.1, "violations" => []}
    assert report["failures"] == 0
    assert length(report["cases"]) == 50
  end

  @tag timeout: 125_000
  test "Flow cost separates setup, execution, storage and fixed-tail recovery" do
    output = Path.expand("tmp/perf/smoke/flow_cost.json")
    report = ScriptRunner.run!("test/perf/jido_exec/flow_cost.exs", output)
    assert Result.validate(report) == []
    assert report["failures"] == 0
    assert is_binary(report["runic_version"]) and report["runic_version"] != ""
    cases = Map.new(report["cases"], &{&1["id"], &1})

    for shape <- ~w(chain wide), mode <- ~w(build exec durable resume), size <- [4, 8, 16] do
      row = Map.fetch!(cases, "#{mode}/#{shape}/#{size}")
      assert row["validated_before_measurement"]
      assert length(row["raw"]) == 2
      assert row["median"]["system_reductions"] == row["system_reductions"]["median"]

      for sample <- row["raw"] do
        if mode in ~w(durable resume) do
          assert sample["writes"] > 0
          assert sample["written_bytes"] > 0
          assert sample["fact_index_bytes"] in 0..sample["written_bytes"]
          assert sample["read_bytes"] > 0
          assert sample["stored_bytes"] > 0
        else
          assert sample["written_bytes"] == 0
          assert sample["stored_bytes"] == 0
        end

        if shape == "chain" and mode in ~w(exec durable) do
          assert sample["intervals"] == div(size, 4)
          assert is_integer(sample["early_reductions"])
          assert is_integer(sample["late_reductions"])
          assert is_integer(sample["before_first_reductions"])
          assert is_integer(sample["from_last_reductions"])
        end
      end
    end

    assert is_boolean(report["runic_prepare_one"])
    assert byte_size(report["runic_build"]) == 64
    refute report["growth_check"]["enforced"]
    assert length(report["span"]) == 8

    for point <- report["span"] do
      first = cases[point["from"]]
      last = cases[point["to"]]
      assert first["size"] == 4
      assert last["size"] == 16
      ratio = last["median"]["system_reductions"] / first["median"]["system_reductions"]
      assert point["metrics"]["system_reductions"]["exponent"] == Float.round(:math.log(ratio) / :math.log(4), 3)
    end

    assert length(report["growth"]) == 16

    for point <- report["growth"] do
      a = cases[point["from"]]
      b = cases[point["to"]]
      delta = b["median"]["system_reductions"] - a["median"]["system_reductions"]
      assert point["metrics"]["system_reductions"]["delta_per_added_step"] == delta / (b["size"] - a["size"])
    end

    for mode <- ~w(exec durable) do
      assert Map.has_key?(cases, "#{mode}/list/50100")
      assert Map.has_key?(cases, "#{mode}/binary/17825792")
    end

    for n <- [1, 4, 8], do: assert(is_number(cases["batch/exec/#{n}"]["indicators"]["flows_per_second"]))
    # An inactive payload must not be read to reconstruct completed work.
    small = cases["resume/inactive/1024"]["median"]["read_bytes"]
    large = cases["resume/inactive/4194304"]["median"]["read_bytes"]
    assert large <= small + 65_536
    assert cases["durable/binary/17825792"]["indicators"]["written_per_payload_byte"] < 1.1
  end

  test "the execution runner validates its work and writes a complete report" do
    root = Path.expand("tmp/perf/smoke")
    File.mkdir_p!(root)

    reports =
      for repetition <- 1..2 do
        output = Path.join(root, "flow_run-#{repetition}.json")
        report = ScriptRunner.run!("test/perf/jido_exec/flow_run.exs", output)
        assert Result.validate(report) == []
        assert report["settings"]["profile"] == "quick"
        assert Enum.all?(report["cases"], &(&1["validated_before_measurement"] == true))
        report
      end

    assert reports |> Enum.map(&Result.case_inventory/1) |> Enum.uniq() |> length() == 1
  end

  test "the scaling runner validates every shape and reports a growth exponent" do
    root = Path.expand("tmp/perf/smoke")
    File.mkdir_p!(root)

    report = ScriptRunner.run!("test/perf/jido_exec/flow_scaling.exs", Path.join(root, "flow_scaling.json"))

    assert Result.validate(report) == []
    assert Enum.all?(report["cases"], &(&1["validated_before_measurement"] == true))
    assert Enum.map(report["scaling"], & &1["shape"]) == ~w(chain wide loop map payload)

    for shape <- report["scaling"] do
      assert length(shape["points"]) == 2
      assert is_float(shape["elapsed_exponent"])
      assert is_float(shape["reductions_exponent"])
    end
  end
end
