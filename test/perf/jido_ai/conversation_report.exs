Code.require_file("../support/result.exs", __DIR__)

defmodule Jido.Test.Perf.Conversation.Report do
  @moduledoc false

  alias Jido.Test.Perf.Result

  @id "jido.ai.react.conversation"
  @target 1.1
  @sizes [8, 16, 32, 64, 128, 256, 512, 1_000]

  def write!(directory) do
    run = directory |> Path.join("run.json") |> File.read!() |> JSON.decode!()
    turns = directory |> Path.join("turns.jsonl") |> File.stream!() |> Enum.map(&JSON.decode!/1)
    count = run["turns"]
    true = Enum.map(turns, & &1["turn"]) == Enum.to_list(1..count)
    profile = if count == 2, do: "quick", else: run["mode"]

    settings = %{
      input_size: "#{count} #{run["load"]} Turns",
      run: run,
      git_revision: Map.fetch!(run, "git_revision"),
      checkout_dirty: Map.fetch!(run, "checkout_dirty")
    }

    rows = Enum.map(turns, &Map.put(&1, "id", "turn/#{&1["turn"]}"))
    summary = summarize(rows, run["mode"], run["load"])

    report =
      Result.validate!(%{
        benchmark_result_schema_version: Result.schema_version(),
        metadata: Result.metadata(@id, profile, settings),
        cases: rows,
        summary: summary
      })

    File.write!(Path.join(directory, "report.json"), JSON.encode!(report))
    IO.puts(JSON.encode!(summary))
    if summary.status == :failed, do: raise("conversation growth exceeded the budget")
  end

  def summarize(rows, mode, load) do
    # Each fixed fixture adds two or eleven visible messages per request.
    # The first measurement after admission fills the window is Turn 33 or 6.
    fill = if load == "simple", do: 32, else: 5
    steady = if mode == "bounded", do: Enum.drop(rows, fill), else: []
    growth = growth(steady)
    latency = Enum.sort(Enum.map(steady, & &1["us"]))

    failures = Enum.filter(growth, &(&1.reductions > @target or &1.written > @target))

    status =
      cond do
        failures != [] -> :failed
        growth == [] -> :insufficient_data
        true -> :passed
      end

    %{
      status: status,
      target: @target,
      turns: length(rows),
      entries: Enum.sum(Enum.map(rows, & &1["entries"])),
      max_session_bytes: Enum.max_by(rows, & &1["session_bytes"])["session_bytes"],
      max_history_reads: Enum.max_by(rows, & &1["history_reads"])["history_reads"],
      cumulative: growth(rows),
      steady: growth,
      steady_turns: length(steady),
      latency_us: %{p50: percentile(latency, 50), p95: percentile(latency, 95), p99: percentile(latency, 99)}
    }
  end

  defp percentile([], _), do: nil
  defp percentile(samples, p), do: Enum.at(samples, div(length(samples) * p + 99, 100) - 1)

  defp growth(rows) do
    n = length(rows)
    sizes = Enum.filter(@sizes, &(&1 <= n))
    # Use the actual ratio for the final interval, including 512 to 1,000.
    sizes = if n >= 16 and n > 1.5 * List.last(sizes), do: sizes ++ [n], else: sizes

    for [a, b] <- Enum.chunk_every(sizes, 2, 1, :discard) do
      %{from: a, to: b, reductions: exponent(rows, a, b, "reductions"), written: exponent(rows, a, b, "written")}
    end
  end

  defp exponent(rows, a, b, key) do
    x = rows |> Enum.take(a) |> Enum.map(&Map.fetch!(&1, key)) |> Enum.sum()
    y = rows |> Enum.take(b) |> Enum.map(&Map.fetch!(&1, key)) |> Enum.sum()
    :math.log(y / x) / :math.log(b / a)
  end
end
