defmodule Jido.Test.Perf.Durable.Step do
  use Jido.Action, name: "perf_durable_step"

  @impl true
  def run(%{request: id, index: i, value: <<n::64, _::960>>, delay: delay}, _) do
    start = System.monotonic_time()
    if delay > 0, do: Process.sleep(delay)
    result = %{value: <<n + i::64, 0::960>>}
    true = :ets.insert_new(__MODULE__, {{id, i}, start, System.monotonic_time()})
    {:ok, result}
  end
end

defmodule Jido.Test.Perf.Durable.Workload do
  @moduledoc false
  alias Jido.{Durable, Exec, Flow, Signal}
  alias Jido.Flow.Ref
  alias Jido.Test.Perf.Durable.Step

  @instance __MODULE__.Instance
  @deadline 30_000

  def instance, do: @instance

  def chain(n, wait? \\ false) do
    steps =
      for i <- 1..n do
        source = if i == 1, do: Ref.input(:value), else: Ref.result("s#{i - 1}", :value)
        step(i, source, 0)
      end

    components =
      if wait? do
        {prefix, [tail]} = Enum.split(steps, n - 1)
        gate = %{kind: :await, name: "gate", event: "perf.continue", needs: ["s#{n - 1}"]}
        prefix ++ [gate, Map.put(tail, :needs, ["gate"])]
      else
        steps
      end

    Flow.new!(%{name: "perf_chain_#{n}", components: components, output: Ref.result("s#{n}")})
  end

  # A short delay makes overlapping Actions observable. Chain cases have no delay.
  def branches(:wide) do
    steps = for i <- 1..8, do: step(i, Ref.input(:value), 5)
    output = %{items: Enum.map(steps, &Ref.result(&1.name))}
    Flow.new!(%{name: "perf_wide", components: steps, output: output})
  end

  def branches(:map) do
    map = %{
      kind: :map,
      name: "items",
      collection: Enum.to_list(1..8),
      action: Step,
      params: params(Ref.item(), Ref.input(:value), 5)
    }

    Flow.new!(%{name: "perf_map", components: [map], output: %{items: Ref.result("items")}})
  end

  defp step(i, source, delay),
    do: %{kind: :step, name: "s#{i}", action: Step, params: params(i, source, delay)}

  defp params(i, source, delay),
    do: %{index: i, value: source, request: Ref.input(:request), delay: delay}

  def expected(:chain, n, id), do: %{value: <<id + div(n * (n + 1), 2)::64, 0::960>>}
  def expected(_, n, id), do: %{items: for(i <- 1..n, do: %{value: <<id + i::64, 0::960>>})}

  def input(id), do: %{request: id, value: <<id::64, 0::960>>}

  def run(:exec, flow, id), do: Exec.run(flow, input(id), %{}, deadline_ms: @deadline, max_concurrency: 8)

  def run(_, flow, id) do
    with {:ok, %{state: :completed, ref: ref}} <- start(flow, id) do
      Durable.result(@instance, ref)
    end
  end

  def start(flow, id) do
    signal = Signal.new!("perf.start", input(id), source: "/perf", id: to_string(id))
    Durable.start(@instance, flow, signal, operation_timeout: @deadline, exec_opts: [max_concurrency: 8])
  end

  def continue(ref, wait, signal) do
    {:ok, %{state: :completed, ref: ^ref}} =
      Durable.signal(@instance, ref, wait, signal, operation_timeout: @deadline)

    Durable.result(@instance, ref)
  end

  def check_retry!(ref, wait, signal, expected) do
    {:ok, ^expected} = continue(ref, wait, signal)
    conflict = %{signal | data: %{different: true}}
    {:error, %{details: %{reason: :conflicting_input_id}}} = Durable.signal(@instance, ref, wait, conflict)
    {:ok, ^expected} = Durable.result(@instance, ref)
  end

  def check_actions!(id, indices) do
    for i <- indices do
      [{{^id, ^i}, start, finish}] = :ets.take(Step, {id, i})
      {start, finish}
    end
  end

  def peak_actions(intervals) do
    intervals
    |> Enum.flat_map(fn {first, last} -> [{first, 1}, {last, -1}] end)
    |> Enum.sort()
    |> Enum.scan(0, fn {_, delta}, active -> active + delta end)
    |> Enum.max()
  end
end
