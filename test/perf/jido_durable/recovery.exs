Code.require_file("../support/child_process.exs", __DIR__)

defmodule Jido.Test.Perf.Durable.Effect do
  use Jido.Action, name: "perf_durable_effect"
  alias Jido.Test.Perf.Durable.Repo

  # Commit an application effect independently of Jido. The unique key on
  # effects protects it against retries. The attempts table has no such key.
  @impl true
  def run(%{request: id, index: i}, _) do
    Repo.query!(
      """
      WITH attempt AS (
        INSERT INTO attempts VALUES ($1,$2) RETURNING request, item
      )
      INSERT INTO effects SELECT * FROM attempt ON CONFLICT DO NOTHING
      """,
      [id, i]
    )

    if i == 3 and Process.whereis(__MODULE__) do
      send(__MODULE__, :effect_committed)
      Process.sleep(:infinity)
    end

    {:ok, %{item: i}}
  end
end

defmodule Jido.Test.Perf.Durable.Recovery do
  @moduledoc false
  alias Jido.{Durable, Flow, Signal}
  alias Jido.Flow.Ref
  alias Jido.Test.Perf.ChildProcess
  alias Jido.Test.Perf.Durable.{Effect, Repo, Storage, Workload}

  def setup do
    Repo.query!("CREATE TABLE attempts (request text NOT NULL, item integer NOT NULL)")
    Repo.query!("CREATE TABLE effects (LIKE attempts, PRIMARY KEY(request,item))")
  end

  def crashes(mode, config) do
    for shape <- ~w(steps map), stage <- ~w(before after) do
      id = "#{mode}/crash/#{shape}/#{stage}"
      child(config, mode, [shape, stage, id])
      [1, 1, 1] = attempts(id)
      instance = Workload.instance()
      {:ok, ref} = Durable.ref(instance, id)

      {us, {:ok, %{state: :waiting, waits: [%{id: wait}]}}} =
        :timer.tc(fn -> Durable.resume(instance, ref, operation_timeout: 30_000) end)

      signal = Signal.new!("perf.continue", %{ok: true}, source: "/perf")
      {:ok, %{items: [%{item: 1}, %{item: 2}, %{item: 3}]}} = Workload.continue(ref, wait, signal)
      [[1], [2], [3]] = Repo.query!("SELECT item FROM effects WHERE request=$1 ORDER BY item", [id]).rows
      counts = attempts(id)
      if stage == "after", do: [1, 1, 1] = counts
      if shape == "steps", do: [1, 1, _] = counts
      total = Enum.sum(counts)
      IO.puts("#{id} attempts=#{inspect(counts)}, recovery=#{us} us")
      %{id: id, recovery_us: us, attempts: total, per_item: counts, repeated_attempts: total - 3, committed_effects: 3}
    end
  end

  defp attempts(id) do
    Repo.query!("SELECT count(*) FROM attempts WHERE request=$1 GROUP BY item ORDER BY item", [id]).rows
    |> List.flatten()
  end

  defp child(config, mode, args) do
    ChildProcess.mix!(
      [
        "run",
        "--no-compile",
        "--no-deps-check",
        Path.join(__DIR__, "child.exs"),
        to_string(config[:port]),
        to_string(mode) | args
      ],
      env: [{"JIDO_PERF_PG_PASSWORD", config[:password]}]
    )
  end

  def cold(mode, ref, wait, config) do
    output = child(config, mode, ["cold", ref.id, wait])
    [_, us, calls, bytes, pool, memory] = Regex.run(~r/verified (\d+) (\d+) (\d+) (\d+) (\d+)/, output)

    {String.to_integer(us),
     %{
       sql_calls: String.to_integer(calls),
       written_bytes: String.to_integer(bytes),
       pool_wait_us: String.to_integer(pool),
       memory_bytes: String.to_integer(memory)
     }}
  end

  def finish_wait(ref, wait) do
    id = String.to_integer(ref.id)
    signal = Signal.new!("perf.continue", %{ok: true}, source: "/perf")
    expected = Workload.expected(:chain, 10, id)
    Storage.reset()
    {us, {:ok, ^expected}} = :timer.tc(fn -> Workload.continue(ref, wait, signal) end)
    metrics = Storage.metrics()
    Workload.check_retry!(ref, wait, signal, expected)
    Workload.check_actions!(id, [10])
    {us, metrics}
  end

  def fault_flow(shape) do
    {steps, last, items} = components(shape)
    gate = %{kind: :await, name: "gate", event: "perf.continue", needs: [last]}
    Flow.new!(%{name: "fault_#{shape}", components: steps ++ [gate], output: %{items: items}})
  end

  defp components("map") do
    map = %{
      kind: :map,
      name: "batch",
      collection: [1, 2, 3],
      action: Effect,
      params: %{request: Ref.input(:request), index: Ref.item()}
    }

    {[map], "batch", Ref.result("batch")}
  end

  defp components("steps") do
    steps =
      for i <- 1..3 do
        %{
          kind: :step,
          name: "s#{i}",
          action: Effect,
          params: %{request: Ref.input(:request), index: i},
          needs: if(i == 1, do: [], else: ["s#{i - 1}"])
        }
      end

    {steps, "s3", Enum.map(steps, &Ref.result(&1.name))}
  end
end
