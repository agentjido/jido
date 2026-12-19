# Run only in a guarded benchmark child. Never terminate the caller's VM.
System.fetch_env!("JIDO_PERF_CHILD_TIMEOUT_MS")
Code.require_file("../support/runner.exs", __DIR__)
Code.require_file("workload.exs", __DIR__)
Code.require_file("storage.exs", __DIR__)
Code.require_file("recovery.exs", __DIR__)

alias Jido.{Durable, Signal}
alias Jido.Test.Perf.Durable.{Effect, Recovery, Storage, Workload}

[port, mode | args] = System.argv()
layout = Map.fetch!(%{"packed" => :packed, "separate" => :separate, "native" => :native}, mode)
Jido.Test.Perf.Runner.await_catalog!()

Storage.with_repo(String.to_integer(port), System.fetch_env!("JIDO_PERF_PG_PASSWORD"), fn ->
  Storage.with_instance(layout, fn ->
    instance = Workload.instance()

    case args do
      ["cold", id, wait] ->
        {:ok, ref} = Durable.ref(instance, id)
        {us, m} = Recovery.finish_wait(ref, wait)
        IO.puts("verified #{us} #{m.sql_calls} #{m.written_bytes} #{m.pool_wait_us} #{m.memory_bytes}")

      [shape, stage, id] ->
        flow = Recovery.fault_flow(shape)
        signal = Signal.new!("perf.fault", %{request: id}, id: id, source: "/perf")
        start = fn -> Durable.start(instance, flow, signal, exec_opts: [max_concurrency: 1]) end

        case stage do
          "before" ->
            Process.register(self(), Effect)
            Task.start_link(start)

            receive do
              :effect_committed -> :ok
            after
              30_000 -> raise "effect did not commit"
            end

          "after" ->
            {:ok, %{state: :waiting}} = start.()
        end

        :erlang.halt(0, flush: false)
    end
  end)
end)
