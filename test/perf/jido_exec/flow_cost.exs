Code.require_file("../support/runner.exs", __DIR__)
Code.require_file("../support/flow_meter.exs", __DIR__)
Code.require_file("../support/flow_fixtures.exs", __DIR__)

defmodule Jido.Test.Perf.Flow.CostStep do
  use Jido.Action, name: "perf_cost_step"

  @impl true
  def run(%{index: index, value: value}, _context) do
    Jido.Test.Perf.Flow.Meter.enter(index)
    {:ok, %{value: value + index}}
  end

  def run(%{payload: kind, size: size, label: label}, _context) do
    Jido.Test.Perf.Flow.Meter.enter(label)

    data =
      case kind do
        :list -> Enum.to_list(1..size)
        :binary -> :binary.copy(<<42>>, size)
      end

    {:ok, %{data: data}, [label]}
  end
end

defmodule Jido.Test.Perf.Flow.Cost do
  @moduledoc false
  alias Jido.{Durable, Exec, Flow, Signal}
  alias Jido.Flow.Ref
  alias Jido.Test.Perf.Flow.{CostStep, Meter, StaticFlow}
  alias Jido.Test.Perf.Runner

  @profiles %{
    "quick" => %{sizes: [4, 8, 16], samples: 2, warmup: 1},
    "standard" => %{sizes: [16, 32, 64], samples: 3, warmup: 1},
    "stress" => %{sizes: [16, 32, 64, 128, 256], samples: 3, warmup: 1}
  }
  @instance __MODULE__.Instance
  @input %{value: 0}
  @modes [:build, :exec, :durable, :resume]
  @inactive_bytes [1_024, 65_536, 4_194_304]
  @callers [1, 4, 8]
  @batch 16

  def main(argv) do
    check? = "--check-growth" in argv
    options = Runner.options!(List.delete(argv, "--check-growth"), "flow_cost")

    prepare_one? = check_support!(check?, options)

    settings = Runner.profile!(options.profile, @profiles)
    Runner.await_catalog!()
    Meter.open()

    {:ok, supervisor} =
      Supervisor.start_link(
        [
          {Jido, name: @instance, namespace: "perf/flow-cost", persistence: {Meter, table: Meter}}
        ],
        strategy: :one_for_one
      )

    cases =
      try do
        baseline = %{tasks: Runner.task_children(), records: Meter.initial_records(), bytes: Meter.stored_bytes()}

        series =
          for shape <- [:chain, :wide], mode <- @modes, size <- settings.sizes do
            measure("#{mode}/#{shape}/#{size}", size, settings, baseline, fn ->
              workload(mode, shape, size)
            end)
          end

        probes =
          for {kind, size} <- [list: 50_100, binary: 17 * 1_048_576], mode <- [:exec, :durable] do
            measure("#{mode}/#{kind}/#{size}", size, settings, baseline, fn ->
              payload(mode, kind, size)
            end)
          end

        history =
          for bytes <- @inactive_bytes do
            measure("resume/inactive/#{bytes}", bytes, settings, baseline, fn ->
              step = payload_step("s1", :binary, bytes)
              resume(%{name: "inactive", components: [step], output: %{}}, ["s1"], ["s1"], {:ok, %{value: 0}, ["s1"]})
            end)
          end

        load =
          for callers <- @callers do
            measure("batch/exec/#{callers}", callers, settings, baseline, fn -> batch(callers) end)
          end

        series ++ probes ++ history ++ load
      after
        Supervisor.stop(supervisor)
        Meter.close()
      end

    failures = Enum.count(cases, &Map.has_key?(&1, :error))
    violations = Meter.growth_violations(cases, settings.sizes)

    Runner.report!("jido.exec.flow_cost", options, settings, cases, %{
      runic_version: to_string(Application.spec(:runic, :vsn)),
      runic_prepare_one: prepare_one?,
      runic_build: runic_build(),
      growth_check: %{enforced: check?, limit: Meter.growth_limit(), violations: violations},
      failures: failures,
      span: span(cases, settings.sizes),
      growth: growth(cases),
      method:
        "Preflight each case. Check every result and Action count. Measure build, immediate run, ETS start and one remaining Action after a wait separately. Exclude setup and result checks."
    })

    if failures > 0, do: Mix.raise("#{failures} Flow cost cases failed. See the saved report.")
    if check? and violations != [], do: Mix.raise("Flow reductions exceed the target for #{inspect(violations)}")
  end

  defp check_support!(check?, options) do
    if check? and options.profile != "stress", do: Mix.raise("--check-growth requires --profile stress")
    Code.ensure_loaded!(Runic.Workflow)
    prepare_one? = function_exported?(Runic.Workflow, :prepare_one, 1)
    if check? and not prepare_one?, do: Mix.raise("The growth check requires Runic with prepare_one/1")
    prepare_one?
  end

  # A local Runic checkout can report the same version as the released package.
  defp runic_build do
    [Runic.Workflow, Runic.Workflow.Execution, Runic.Workflow.Join, Runic.Runner.Worker]
    |> Enum.map(& &1.module_info(:md5))
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp measure(id, size, settings, baseline, fixture) do
    {prepare, check} = fixture.()

    before_sample = fn ->
      Meter.reset(baseline.records)
      operation = prepare.()
      Meter.mark(:start)
      operation
    end

    verify = fn result ->
      Meter.mark(:stop)
      counts = Map.put(Meter.io_counts(), :stored_bytes, Meter.stored_bytes() - baseline.bytes)

      try do
        Map.merge(counts, check.(result))
      after
        Runner.await_task_children!(baseline.tasks)
      end
    end

    result = Runner.measure_prepared!(id, before_sample, verify, settings)

    medians =
      Map.new(Map.keys(hd(result.raw)), fn key ->
        {key, Runner.distribution(result.raw, key).median}
      end)

    derived = indicators(id, size, medians)

    IO.puts(
      "#{id} #{medians.elapsed_us} us, #{medians.system_reductions} reductions, #{medians.read_bytes} B read, #{medians.written_bytes} B written"
    )

    Map.merge(result, %{size: size, median: medians, indicators: derived})
  rescue
    error -> failure(id, size, Exception.message(error))
  catch
    kind, reason -> failure(id, size, inspect({kind, reason}, limit: 10))
  end

  defp indicators("batch/" <> _, _size, m), do: %{flows_per_second: @batch * 1_000_000 / max(m.elapsed_us, 1)}

  defp indicators("durable/binary/" <> _, size, m), do: %{written_per_payload_byte: m.written_bytes / size}

  defp indicators(_id, size, %{early_reductions: early, late_reductions: late} = m) when early > 0 do
    %{
      reductions_per_step: m.system_reductions / size,
      late_to_early: late / early,
      written_bytes_per_step: m.written_bytes / size
    }
  end

  defp indicators(_id, _size, _m), do: %{}

  defp failure(id, size, reason) do
    message = String.slice(reason, 0, 500)
    IO.puts("#{id} failed: #{message}")
    %{id: id, size: size, error: message}
  end

  defp workload(mode, shape, size) do
    steps = cost_steps(shape, size)

    {output, expected} =
      case shape do
        :chain -> {Ref.result("s#{size}"), %{value: div(size * (size + 1), 2)}}
        :wide -> {Map.new(steps, &{&1.name, Ref.result(&1.name, :value)}), Map.new(1..size, &{"s#{&1}", &1})}
      end

    spec = %{name: "cost_#{shape}_#{size}", components: steps, output: output}

    case mode do
      :build ->
        build_workload(spec, steps)

      :resume ->
        parents = if shape == :wide, do: Enum.map(steps, & &1.name), else: ["s#{size}"]
        resume(spec, parents, 1..size, {:ok, %{value: 0}})

      _ ->
        run(mode, Flow.new!(spec), {:ok, expected}, fn ->
          workload_counters(shape, size)
        end)
    end
  end

  defp workload_counters(shape, size) do
    Meter.check_entries!(1..size)
    if shape == :chain, do: Meter.windows(size), else: %{}
  end

  defp cost_steps(shape, size) do
    for i <- 1..size do
      source = if shape == :chain and i > 1, do: Ref.result("s#{i - 1}", :value), else: Ref.input(:value)
      %{kind: :step, name: "s#{i}", action: CostStep, params: %{index: i, value: source}}
    end
  end

  defp build_workload(spec, steps) do
    prepare = fn -> fn -> spec |> Flow.new!() |> Exec.Compiler.compile!() end end

    check = fn program ->
      check_program!(program, steps)
    end

    {prepare, check}
  end

  defp check_program!(program, steps) do
    for step <- steps do
      unless Runic.Workflow.get_component(program, step.name), do: raise("missing #{step.name}")
    end

    %{}
  end

  defp run(mode, flow, expected, counters) do
    prepare = prepare_run(mode, flow)

    {prepare,
     fn result ->
       actual = if mode == :exec, do: result, else: completed(result)
       verify!(actual, expected)
       counters.()
     end}
  end

  defp prepare_run(:exec, flow) do
    fn -> fn -> Exec.run(flow, @input, %{}, deadline_ms: 30_000) end end
  end

  defp prepare_run(:durable, flow) do
    fn ->
      input = signal("start")
      fn -> Durable.start(@instance, flow, input, operation_timeout: 30_000) end
    end
  end

  # The measured tail has one Action regardless of prefix length or width.
  defp resume(spec, parents, indices, expected) do
    wait = %{kind: :await, name: "gate", event: "perf.continue", needs: parents}

    tail = %{
      kind: :step,
      name: "tail",
      action: CostStep,
      params: %{index: 0, value: Ref.input(:value)},
      needs: ["gate"]
    }

    flow = Flow.new!(%{spec | components: spec.components ++ [wait, tail], output: Ref.result("tail")})

    prepare = fn ->
      {:ok, %{state: :waiting, ref: ref, waits: [%{id: id}]}} =
        Durable.start(@instance, flow, signal("start"), operation_timeout: 30_000)

      Meter.check_entries!(indices)
      continue = signal("continue")
      Meter.reset_io()
      fn -> Durable.signal(@instance, ref, id, continue, operation_timeout: 30_000) end
    end

    {prepare,
     fn result ->
       verify!(completed(result), expected)
       Meter.check_entries!(indices)
       Meter.check_entries!([0])
       %{}
     end}
  end

  defp payload(mode, kind, size) do
    labels = if kind == :list, do: ["a", "b"], else: ["a"]

    steps = Enum.map(labels, &payload_step(&1, kind, size))

    flow = Flow.new!(%{name: "cost_#{kind}", components: steps, output: Ref.result("a")})
    data = if kind == :list, do: Enum.to_list(1..size), else: :binary.copy(<<42>>, size)

    run(mode, flow, {:ok, %{data: data}, labels}, fn ->
      Meter.check_entries!(labels)
      %{}
    end)
  end

  defp payload_step(label, kind, size) do
    %{kind: :step, name: label, action: CostStep, params: %{label: label, payload: kind, size: size}}
  end

  defp batch(callers) do
    operation = fn ->
      1..@batch
      |> Task.async_stream(fn id -> Exec.run(StaticFlow, %{value: id}, %{}, deadline_ms: 30_000) end,
        max_concurrency: callers,
        timeout: 35_000,
        on_timeout: :kill_task
      )
      |> Enum.to_list()
    end

    expected = for id <- 1..@batch, do: {:ok, {:ok, %{value: id}}}

    {fn -> operation end,
     fn results ->
       verify!(results, expected)
       %{}
     end}
  end

  defp signal(event), do: Signal.new!("perf." <> event, @input, source: "/perf")
  defp completed({:ok, %{state: :completed, ref: ref}}), do: Durable.result(@instance, ref)

  defp completed({:ok, %{state: :failed, ref: ref}}),
    do: raise("durable failure: #{inspect(Durable.result(@instance, ref), limit: 12)}")

  defp completed(other), do: raise("unexpected durable status: #{inspect(other, limit: 12)}")
  defp verify!(actual, expected) when actual === expected, do: :ok
  defp verify!(actual, _), do: raise("incorrect result: #{inspect(actual, limit: 12)}")

  defp span(cases, sizes) do
    cases
    |> Enum.filter(&(&1.size in [hd(sizes), List.last(sizes)]))
    |> growth()
  end

  defp growth(cases) do
    for [a, b] <- Enum.chunk_every(cases, 2, 1, :discard),
        Path.dirname(a.id) == Path.dirname(b.id),
        not String.starts_with?(a.id, ["batch/", "resume/inactive/"]),
        Map.has_key?(a, :median),
        Map.has_key?(b, :median) do
      metrics =
        for key <- [:elapsed_us, :system_reductions, :written_bytes, :read_bytes, :fact_index_bytes, :stored_bytes],
            x = a.median[key],
            y = b.median[key],
            x > 0 and y > 0,
            into: %{} do
          {key,
           %{
             exponent: Float.round(:math.log(y / x) / :math.log(b.size / a.size), 3),
             delta_per_added_step: (y - x) / (b.size - a.size)
           }}
        end

      %{from: a.id, to: b.id, metrics: metrics}
    end
  end
end

Jido.Test.Perf.Flow.Cost.main(System.argv())
