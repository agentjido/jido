Code.require_file("../support/runner.exs", __DIR__)
Code.require_file("workload.exs", __DIR__)
Code.require_file("storage.exs", __DIR__)

defmodule Jido.Test.Perf.Durable.Load do
  @moduledoc false

  alias Jido.Test.Perf.Durable.{Step, Storage, Workload}

  @callers 64
  @pending 4096
  @second 1_000_000

  def percentiles(values) do
    sorted = Enum.sort(values)

    Map.new([p50: 50, p95: 95, p99: 99], fn {key, p} ->
      {key, Enum.at(sorted, ceil(length(sorted) * p / 100) - 1)}
    end)
  end

  def stats(rows, seconds) do
    duration = Enum.sum(seconds)
    finish = duration * @second
    latencies = for [_, due, _, _, done, :ok] <- rows, do: done - due
    lags = for [_, due, offered, _, _, _] <- rows, do: offered - due
    failures = for [id, _, _, _, _, outcome] <- rows, outcome != :ok, do: id
    last = Enum.reduce(rows, finish, fn [_, _, _, _, t, _], acc -> max(t, acc) end)
    latency = percentiles(latencies)
    generator = percentiles(lags)
    limited = generator.p99 == nil or generator.p99 > 100_000
    backlog = backlog(rows, duration)
    growing = growing?(backlog, length(rows) / duration)

    %{
      offered: length(rows),
      completed: length(latencies),
      failed_ids: failures,
      outcomes: Enum.frequencies_by(rows, &List.last/1),
      latency_us: latency,
      generator_lag_us: generator,
      generator_limited: limited,
      backlog: backlog,
      backlog_growing: growing,
      drain_us: drain(rows, seconds),
      flows_per_second: length(latencies) * @second / last,
      passed: not limited and not growing and failures == [] and latency.p99 <= @second
    }
  end

  # Count scheduled but unfinished calls at the end of each second.
  defp backlog(rows, seconds) do
    starts = Enum.frequencies_by(rows, fn [_, due | _] -> div(due, @second) end)
    ends = Enum.frequencies_by(rows, fn [_, _, _, _, done, _] -> div(done, @second) end)
    Enum.scan(0..(seconds - 1), 0, fn i, acc -> acc + Map.get(starts, i, 0) - Map.get(ends, i, 0) end)
  end

  defp growing?(backlog, rate) do
    n = max(1, div(length(backlog), 3))
    delta = Enum.sum(Enum.take(backlog, -n)) - Enum.sum(Enum.take(backlog, n))
    delta / n > max(1, rate / 10)
  end

  # Include only requests due before the rate dropped. Later arrivals must
  # not keep this clock running indefinitely.
  defp drain(rows, seconds) do
    cut =
      case seconds do
        [first, second, _] -> (first + second) * @second
        [duration] -> duration * @second
      end

    Enum.reduce(rows, 0, fn [_, due, _, _, done, _], acc -> if due < cut, do: max(acc, done - cut), else: acc end)
  end

  def run(mode, label, phases, seed) do
    flow = Workload.chain(10)
    owner = self()
    pending = :atomics.new(1, [])
    tag = make_ref()
    schedule = schedule(phases, seed)
    seconds = Enum.map(phases, &elem(&1, 0))
    Storage.reset()
    started_at = DateTime.to_iso8601(DateTime.utc_now())
    start = now()
    generator = Task.async(fn -> offer(schedule, owner, tag, start, pending) end)

    rows =
      Stream.repeatedly(fn ->
        receive do
          {^tag, row} -> row
        end
      end)
      |> Stream.take_while(&(&1 != :stop))
      |> Task.async_stream(
        fn row ->
          try do
            request(row, flow, mode, start)
          after
            :atomics.sub(pending, 1, 1)
          end
        end,
        max_concurrency: @callers,
        ordered: false,
        timeout: 90_000
      )
      |> Enum.map(fn {:ok, row} -> row end)

    dropped = Task.await(generator)
    sleep_until(start + Enum.sum(seconds) * @second)
    metrics = Storage.metrics()
    all = Enum.sort(rows ++ dropped)
    true = Enum.map(all, &Enum.at(&1, 1)) == schedule
    summary = stats(all, seconds)
    id = "#{mode}/load/#{label}"

    IO.puts(
      "#{id} completed=#{summary.completed}/#{summary.offered} p99=#{summary.latency_us.p99} us passed=#{summary.passed}"
    )

    Map.merge(summary, metrics)
    |> Map.merge(%{
      id: id,
      started_at: started_at,
      actions: summary.completed * 10,
      seed: seed,
      phases: Enum.map(phases, &Tuple.to_list/1),
      raw: all,
      reconciled: reconcile(all, mode)
    })
  end

  # A dedicated process follows a seeded Poisson schedule. It never waits
  # for a prior response. Keep the client queue bounded even on total failure.
  defp offer(schedule, owner, tag, start, pending) do
    dropped =
      Enum.reduce(schedule, [], fn due, acc ->
        sleep_until(start + due)
        id = System.unique_integer([:positive, :monotonic])
        offered = now() - start

        if :atomics.add_get(pending, 1, 1) > @pending do
          :atomics.sub(pending, 1, 1)
          [[id, due, offered, nil, offered, :dropped] | acc]
        else
          send(owner, {tag, {id, due, offered}})
          acc
        end
      end)

    send(owner, {tag, :stop})
    dropped
  end

  def schedule(phases, seed) do
    {times, _} =
      Enum.flat_map_reduce(phases, {0, :rand.seed_s(:exsss, {1, seed, 0})}, fn {seconds, rate}, {offset, state} ->
        limit = offset + seconds * @second
        {times, next} = arrivals(offset, limit, rate, state, [])
        {times, {limit, next}}
      end)

    times
  end

  defp arrivals(t, limit, rate, state, acc) do
    {u, next} = :rand.uniform_s(state)
    due = t + max(1, round(-:math.log(1 - u) * @second / rate))
    if due >= limit, do: {Enum.reverse(acc), next}, else: arrivals(due, limit, rate, next, [due | acc])
  end

  defp request({id, due, offered}, flow, mode, start) do
    expected = Workload.expected(:chain, 10, id)
    dispatched = now() - start
    result = Workload.run(mode, flow, id)
    finished = now() - start

    outcome =
      case result do
        {:ok, ^expected} ->
          Workload.check_actions!(id, 1..10)
          :ok

        {:error, :execution_busy} ->
          :busy

        {:error, %{details: %{reason: :timeout}}} ->
          :timeout

        {:error, _} ->
          :error

        _ ->
          :incorrect_result
      end

    [id, due, offered, dispatched, finished, outcome]
  end

  defp reconcile(rows, mode) do
    for [id, _, _, _, _, reason] <- rows, reason not in [:ok, :dropped] do
      for i <- 1..10, do: :ets.take(Step, {id, i})
      %{id: id, outcome: reason, stored: stored(mode, id)}
    end
  end

  defp stored(:exec, _), do: :none

  defp stored(_, id) do
    instance = Workload.instance()
    {:ok, ref} = Jido.Durable.ref(instance, to_string(id))
    expected = Workload.expected(:chain, 10, id)

    case Jido.Durable.result(instance, ref) do
      {:ok, ^expected} -> :confirmed
      {:ok, _} -> :incorrect
      _ -> :unresolved
    end
  end

  defp now, do: System.monotonic_time(:microsecond)

  defp sleep_until(time) do
    remaining = time - now()
    if remaining > 0, do: Process.sleep(div(remaining + 999, 1000))
  end
end

defmodule Jido.Test.Perf.Durable.Capacity do
  @moduledoc false
  alias Jido.Test.Perf.Durable.{Load, Repo, Storage, Workload}

  def run(layout, profile, progress) do
    seconds = if profile == "stress", do: %{probe: 20, confirm: 600, base: 30}, else: %{probe: 5, confirm: 10, base: 3}

    {rate, rows} =
      search(fn kind, rate, repeat ->
        trial(layout, "#{kind}/#{rate}/#{repeat}", [{seconds[kind], rate}], repeat, progress)
      end)

    if rate do
      phases = [{seconds.base, rate * 0.3}, {2 * seconds.base, rate * 1.5}, {3 * seconds.base, rate * 0.3}]
      burst = trial(layout, "overload", phases, 0, progress)
      {rate, rows ++ [burst]}
    else
      {nil, rows}
    end
  end

  defp trial(layout, name, phases, seed, progress) do
    # Only the private Docker database is in scope. No instance is running.
    Repo.query!(
      "TRUNCATE jido_persistence_records, jido_executions, jido_execution_checkpoints, jido_execution_facts, jido_execution_waits, jido_execution_tool_receipts"
    )

    row =
      Storage.with_instance(layout, fn ->
        {:ok, _} = Workload.run(layout, Workload.chain(10), 0)
        Workload.check_actions!(0, 1..10)
        Load.run(layout, name, phases, seed)
      end)

    File.write!(progress, [JSON.encode!(row), "\n"], [:append])
    row
  end

  def search(trial), do: probe(trial, 0, 4, [])

  defp probe(trial, lo, rate, acc) do
    row = trial.(:probe, rate, 0)

    cond do
      not row.passed -> refine(trial, lo, rate, [row | acc])
      rate == 128 -> confirm(trial, rate, [row | acc])
      true -> probe(trial, rate, rate * 2, [row | acc])
    end
  end

  defp refine(trial, lo, hi, acc) when hi - lo <= 1, do: confirm(trial, lo, acc)

  defp refine(trial, lo, hi, acc) do
    mid = div(lo + hi, 2)
    row = trial.(:probe, mid, 0)
    if row.passed, do: refine(trial, mid, hi, [row | acc]), else: refine(trial, lo, mid, [row | acc])
  end

  defp confirm(_, 0, acc), do: {nil, Enum.reverse(acc)}

  defp confirm(trial, rate, acc) do
    rows =
      Enum.reduce_while(1..3, acc, fn i, all ->
        row = trial.(:confirm, rate, i)
        if row.passed, do: {:cont, [row | all]}, else: {:halt, [row | all]}
      end)

    if hd(rows).passed, do: {rate, Enum.reverse(rows)}, else: confirm(trial, rate - 1, rows)
  end
end
