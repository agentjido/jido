Code.require_file("../support/runner.exs", __DIR__)
Code.require_file("workload.exs", __DIR__)
Code.require_file("storage.exs", __DIR__)
Code.require_file("recovery.exs", __DIR__)
Code.require_file("load.exs", __DIR__)

defmodule Jido.Test.Perf.Durable.Benchmark do
  @moduledoc false
  alias Jido.Test.Perf.{Catalog, Runner}
  alias Jido.Test.Perf.Durable.{Capacity, Load, Recovery, Storage, Workload}

  @suite "jido.durable.local"

  def main(argv) do
    {options, settings} = options!(argv)
    source = Runner.source()
    started = DateTime.to_iso8601(DateTime.utc_now())
    Runner.await_catalog!()
    local = Enum.flat_map([:exec, :ets], &measure(&1, settings, nil))

    {db, postgres, rates} =
      if settings.postgres do
        Storage.with_postgres(fn config ->
          if settings.recovery, do: Recovery.setup()
          modes = [:separate, :packed, :native]
          baseline = Enum.flat_map(modes, &measure(&1, settings, config))
          {rates, load} = capacity(modes, options)
          {Storage.info(), baseline ++ load, rates}
        end)
      else
        {nil, [], %{}}
      end

    cases = local ++ postgres

    failures = Enum.sum(for %{failed_ids: ids} <- cases, do: length(ids))

    Runner.report!(@suite, options, settings, cases, %{
      failures: failures,
      source_at_start: source,
      started_at: started,
      ended_at: DateTime.to_iso8601(DateTime.utc_now()),
      confirmed_rates: rates,
      database: db,
      runic_version: to_string(Application.spec(:runic, :vsn)),
      method: "Time through result retrieval. Validate outputs and Action visits. Branch probes use a 5 ms delay."
    })

    if failures > 0 or nil in Map.values(rates),
      do: Mix.raise("Incomplete requests or no passing rate. Check the saved report.")
  end

  defp options!(argv) do
    options = Runner.options!(argv -- ["--postgres", "--recovery"], "durable_local")
    profile = Catalog.profile!(Catalog.entry!(@suite), options.profile)

    settings = %{
      recovery: "--recovery" in argv,
      postgres: "--postgres" in argv,
      profile: options.profile,
      samples: profile["sample_count"],
      warmup: profile["warmup"]
    }

    if settings.recovery and not settings.postgres, do: Mix.raise("--recovery requires --postgres")
    if settings.profile == "stress" and not settings.postgres, do: Mix.raise("stress requires --postgres")
    {options, settings}
  end

  defp capacity(_, %{profile: "quick"}), do: {%{}, []}

  defp capacity(modes, options) do
    progress = options.output <> ".trials.jsonl"
    File.mkdir_p!(Path.dirname(progress))
    File.write!(progress, "")

    results =
      for mode <- modes do
        {rate, rows} = Capacity.run(mode, options.profile, progress)
        {{mode, rate}, rows}
      end

    {rates, trials} = Enum.unzip(results)
    {Map.new(rates), List.flatten(trials)}
  end

  defp measure(mode, settings, config) do
    Storage.with_instance(mode, fn ->
      chains = for n <- [3, 10], do: series(mode, :chain, n, Workload.chain(n), settings.samples)
      branches = for shape <- [:wide, :map], do: series(mode, shape, 8, Workload.branches(shape), settings.samples)
      waits = if mode == :exec, do: [], else: [wait(mode, settings.samples, :wait, config)]

      recovery =
        if settings.recovery and mode in [:packed, :separate, :native] do
          [wait(mode, min(settings.samples, 5), :cold, config) | Recovery.crashes(mode, config)]
        else
          []
        end

      load =
        case settings.profile do
          "quick" -> []
          "standard" -> [Load.run(mode, "matched", [{10, 5}], 0)]
          "stress" -> [Load.run(mode, "matched", [{60, 5}], 0)]
        end

      chains ++ branches ++ waits ++ recovery ++ load
    end)
  end

  defp series(mode, shape, n, flow, samples) do
    operation = fn ->
      id = System.unique_integer([:positive, :monotonic])
      expected = Workload.expected(shape, n, id)
      {us, {:ok, ^expected}} = :timer.tc(fn -> Workload.run(mode, flow, id) end)
      intervals = Workload.check_actions!(id, 1..n)
      {us, Workload.peak_actions(intervals)}
    end

    operation.()
    Storage.reset()
    rows = for _ <- 1..samples, do: operation.()
    {times, peaks} = Enum.unzip(rows)

    summary("#{mode}/#{shape}/#{n}", times, Storage.metrics())
    |> Map.merge(%{
      actions: n * samples,
      peak_actions: Enum.max(peaks),
      overlap_counts: Enum.frequencies_by(peaks, &to_string/1)
    })
  end

  defp wait(mode, samples, kind, config) do
    flow = Workload.chain(10, true)

    operation = fn ->
      id = System.unique_integer([:positive, :monotonic])
      {:ok, %{state: :waiting, ref: ref, waits: [%{id: wait}]}} = Workload.start(flow, id)
      Workload.check_actions!(id, 1..9)
      if kind == :cold, do: Recovery.cold(mode, ref, wait, config), else: Recovery.finish_wait(ref, wait)
    end

    if kind == :wait, do: operation.()
    {times, metrics} = Enum.unzip(for _ <- 1..samples, do: operation.())
    totals = Enum.reduce(metrics, fn a, b -> Map.merge(a, b, fn _, x, y -> x + y end) end)

    summary("#{mode}/#{kind}/10", times, %{totals | memory_bytes: List.last(metrics).memory_bytes})
    |> Map.merge(%{duplicate_inert: true, conflict_rejected: true})
  end

  defp summary(id, times, metrics) do
    n = length(times)
    latency = Load.percentiles(times)

    IO.puts("#{id} p50=#{latency.p50} us, p99=#{latency.p99} us")

    Map.merge(metrics, %{
      id: id,
      completed: n,
      failed_ids: [],
      latency_us: latency,
      raw_us: times,
      flows_per_second: n * 1_000_000 / max(1, Enum.sum(times))
    })
  end
end

Jido.Test.Perf.Durable.Benchmark.main(System.argv())
