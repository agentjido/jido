Code.require_file("../support/runner.exs", __DIR__)

defmodule Jido.Test.Perf.Exec.Scaling.Step do
  use Jido.Action, name: "perf_scaling_step"

  @impl true
  def run(%{value: value}, _context), do: {:ok, %{value: value + 1}}
end

defmodule Jido.Test.Perf.Exec.Scaling.Turn do
  use Jido.Action, name: "perf_scaling_turn"

  @impl true
  def run(%{messages: messages, count: count}, _context) do
    message = %{role: "assistant", content: String.duplicate("m", 1_024), index: count}
    {:ok, %{messages: messages ++ [message], count: count + 1}}
  end
end

defmodule Jido.Test.Perf.Exec.Scaling.Item do
  use Jido.Action, name: "perf_scaling_item"

  @impl true
  def run(%{item: item}, _context), do: {:ok, %{doubled: item * 2}}
end

defmodule Jido.Test.Perf.Exec.Scaling.Blob do
  use Jido.Action, name: "perf_scaling_blob"

  @impl true
  def run(%{bytes: bytes}, _context), do: {:ok, %{blob: :binary.copy(<<7>>, bytes)}}
end

defmodule Jido.Test.Perf.Exec.Scaling.Size do
  use Jido.Action, name: "perf_scaling_size"

  @impl true
  def run(%{blob: blob}, _context), do: {:ok, %{bytes: byte_size(blob)}}
end

defmodule Jido.Test.Perf.Exec.Scaling.Loop do
  use Jido.Flow, name: "perf_scaling_loop"

  alias Jido.Test.Perf.Exec.Scaling.Turn

  flow do
    iterate "loop" do
      state Jido.Joi.map(), initial: %{messages: [], count: 0}
      action Turn
      params %{messages: state(:messages), count: state(:count)}
      while state(:count) < input(:turns)
      max_iterations 10_000
    end

    output %{count: result("loop", [:state, :count])}
  end
end

defmodule Jido.Test.Perf.Exec.Scaling.Each do
  use Jido.Flow, name: "perf_scaling_each"

  alias Jido.Test.Perf.Exec.Scaling.Item

  flow do
    map "each", collection: input(:items), action: Item, params: %{item: item()}
    output %{results: result("each")}
  end
end

defmodule Jido.Test.Perf.Exec.Scaling.Payload do
  use Jido.Flow, name: "perf_scaling_payload"

  alias Jido.Test.Perf.Exec.Scaling.{Blob, Size}

  flow do
    step "make", action: Blob, params: %{bytes: input(:bytes)}
    step "size", action: Size, params: %{blob: result("make", :blob)}
    output result("size")
  end
end

defmodule Jido.Test.Perf.Exec.FlowScaling do
  @moduledoc false

  alias Jido.Flow.Ref
  alias Jido.Test.Perf.Exec.Scaling.{Each, Loop, Payload, Step}
  alias Jido.Test.Perf.Runner

  @mib 1_048_576

  # Each shape doubles its size at least once, so the report can state how the
  # cost grows. An exponent near 1 is linear. An exponent near 2 is quadratic.
  @profiles %{
    "quick" => %{
      samples: 2,
      warmup: 1,
      sizes: %{chain: [4, 8], wide: [4, 8], loop: [8, 16], map: [8, 16], payload: [65_536, 131_072]}
    },
    "standard" => %{
      samples: 7,
      warmup: 2,
      sizes: %{
        chain: [10, 20, 40, 80],
        wide: [8, 16, 32, 64],
        loop: [50, 100, 200, 400],
        map: [250, 1_000, 4_000],
        payload: [@mib, 4 * @mib, 16 * @mib]
      }
    },
    "stress" => %{
      samples: 5,
      warmup: 1,
      sizes: %{
        chain: [40, 80, 160, 320],
        wide: [64, 128, 256, 512],
        loop: [400, 800, 1_600, 3_200],
        map: [2_500, 10_000, 40_000],
        payload: [4 * @mib, 16 * @mib, 64 * @mib]
      }
    }
  }

  @shapes [:chain, :wide, :loop, :map, :payload]

  def main(argv) do
    options = Runner.options!(argv, "flow_scaling")
    settings = Runner.profile!(options.profile, @profiles)
    await_catalog!()
    baseline = Runner.task_children()

    measured =
      for shape <- @shapes, size <- Map.fetch!(settings.sizes, shape) do
        {operation, expected} = workload(shape, size)
        check = &check_result!(&1, expected, baseline)
        {shape, size, Runner.measure!("#{shape}_#{size}", operation, check, settings)}
      end

    after_run = Runner.task_children()

    Runner.report!("jido.exec.flow_scaling", options, settings, Enum.map(measured, &elem(&1, 2)), %{
      scaling: Enum.map(@shapes, &scaling(&1, measured)),
      cleanup: %{
        task_children_before: MapSet.size(baseline),
        task_children_after: MapSet.size(after_run)
      }
    })
  end

  # The application scans every loaded module after it starts. That work
  # competes with the first samples, so measurement waits for it to finish.
  defp await_catalog!(attempts \\ 600)
  defp await_catalog!(0), do: raise("the Catalog scan did not finish before measurement")

  defp await_catalog!(attempts) do
    if Jido.Catalog.Discovery.ready?() do
      :ok
    else
      Process.sleep(50)
      await_catalog!(attempts - 1)
    end
  end

  defp workload(:chain, size) do
    components =
      for index <- 1..size do
        source = if index == 1, do: Ref.input(:value), else: Ref.result("s#{index - 1}", :value)
        %{kind: :step, name: "s#{index}", action: Step, params: %{value: source}}
      end

    flow =
      Jido.Flow.new!(%{
        name: "perf_scaling_chain_#{size}",
        components: components,
        output: %{value: Ref.result("s#{size}", :value)}
      })

    {fn -> Jido.Exec.run(flow, %{value: 0}) end, %{value: size}}
  end

  defp workload(:wide, size) do
    names = Enum.map(1..size, &"s#{&1}")

    flow =
      Jido.Flow.new!(%{
        name: "perf_scaling_wide_#{size}",
        components: Enum.map(names, &%{kind: :step, name: &1, action: Step, params: %{value: Ref.input(:value)}}),
        output: Map.new(names, &{&1, Ref.result(&1, :value)})
      })

    {fn -> Jido.Exec.run(flow, %{value: 0}) end, Map.new(names, &{&1, 1})}
  end

  defp workload(:loop, size), do: {fn -> Jido.Exec.run(Loop, %{turns: size}) end, %{count: size}}

  defp workload(:map, size) do
    items = Enum.to_list(1..size)
    {fn -> Jido.Exec.run(Each, %{items: items}) end, %{results: Enum.map(items, &%{doubled: &1 * 2})}}
  end

  defp workload(:payload, size), do: {fn -> Jido.Exec.run(Payload, %{bytes: size}) end, %{bytes: size}}

  defp check_result!({:ok, expected}, expected, baseline), do: Runner.await_task_children!(baseline)

  defp check_result!(result, _expected, _baseline),
    do: raise("incorrect execution result: #{inspect(result, limit: 8, printable_limit: 200)}")

  defp scaling(shape, measured) do
    points =
      for {^shape, size, result} <- measured do
        %{
          size: size,
          elapsed_us: result.elapsed_us.median,
          system_reductions: result.system_reductions.median
        }
      end

    %{
      shape: shape,
      points: points,
      elapsed_exponent: exponent(points, :elapsed_us),
      reductions_exponent: exponent(points, :system_reductions)
    }
  end

  # The slope between the smallest and largest size on a log-log scale.
  defp exponent(points, key) do
    first = hd(points)
    last = List.last(points)

    Float.round(
      :math.log(max(Map.fetch!(last, key), 1) / max(Map.fetch!(first, key), 1)) /
        :math.log(last.size / first.size),
      2
    )
  end
end

Jido.Test.Perf.Exec.FlowScaling.main(System.argv())
