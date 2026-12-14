Code.require_file("conversation_report.exs", __DIR__)
Code.require_file("../support/child_process.exs", __DIR__)

defmodule Jido.AI.Perf.ConversationTest do
  use ExUnit.Case, async: false

  @moduletag :bench
  @moduletag :tmp_dir

  alias Jido.Test.Perf.{ChildProcess, Result}
  alias Jido.Test.Perf.Conversation.Report

  test "a short conversation verifies all prompts and persists one result per Turn", %{tmp_dir: root} do
    path = Path.join(root, "short")
    assert run("react_conversation", ["bounded", "tools", "2", path]) =~ "exact recall of Turn 1"
    report = Path.join(path, "report.json") |> File.read!() |> JSON.decode!()
    assert Result.validate(report) == []
    assert report["summary"]["status"] == "insufficient_data"
    assert report["summary"]["entries"] == 44
    assert Enum.map(report["cases"], & &1["history_reads"]) == [0, 1]
    assert Enum.all?(report["cases"], &(&1["calls"] == 4 and &1["tools"] == 6))
  end

  @tag :load
  @tag timeout: 120_000
  test "tool guards keep ordered results across the durable history window", %{tmp_dir: root} do
    path = Path.join(root, "guarded")
    assert run("react_conversation", ["bounded", "guarded", "8", path]) =~ "Verified 8 archived Turns"
    report = Path.join(path, "report.json") |> File.read!() |> JSON.decode!()
    assert Result.validate(report) == []
    assert report["summary"]["max_history_reads"] <= 6
    assert Enum.all?(report["cases"], &(&1["calls"] == 4 and &1["tools"] == 6 and &1["tool_errors"] == 2))
  end

  @tag timeout: 180_000
  test "a new VM recovers a committed tool Turn at each handoff boundary", %{tmp_dir: root} do
    for fault <- ["commit", "archive", "ack", "review"] do
      directory = Path.join(root, fault)
      assert run("react_restart", [fault, directory]) =~ "Verified #{fault}"
      assert run("react_restart", ["recover", directory]) =~ "Verified recover"
    end
  end

  test "growth checks exclude window fill and reject either superlinear cost" do
    rows =
      for n <- 1..1_000 do
        cost = min(32, n)

        %{
          "entries" => 4,
          "reductions" => cost,
          "written" => cost,
          "us" => n,
          "session_bytes" => 1,
          "history_reads" => 1
        }
      end

    result = Report.summarize(rows, "bounded", "simple")
    assert result.status == :passed
    assert result.steady_turns == 968
    assert Enum.all?(result.steady, &(&1.reductions == 1.0 and &1.written == 1.0))
    assert List.last(result.steady).to == 968
    assert hd(result.cumulative).reductions > 1.1
    assert result.latency_us.p50 == 516

    for metric <- ["reductions", "written"] do
      regression = Enum.with_index(rows, fn row, i -> Map.put(row, metric, i + 1) end)
      assert Report.summarize(regression, "bounded", "simple").status == :failed
    end
  end

  defp run(script, args) do
    ChildProcess.mix!(["run", "--no-compile", "--no-deps-check", "test/perf/jido_ai/#{script}.exs" | args])
  end
end
