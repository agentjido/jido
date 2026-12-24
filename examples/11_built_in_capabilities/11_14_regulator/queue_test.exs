Code.require_file("queue.ex", __DIR__)

defmodule Jido.Examples.QueueTest do
  use Jido.Test.Case, async: false
  @moduletag :integration
  @moduletag :example

  alias Jido.Examples.Queue.{Controls, SetLimit, Watcher}

  test "one pack observes once and corrects recurring drift with a host grant", %{jido: jido} do
    queue = start_supervised!({Agent, fn -> 12 end})
    context = %{queue: queue}
    assert %{concurrency: %{status: :drift}} = Jido.Regulator.run(Controls, context: context)
    assert Agent.get(queue, & &1) == 12

    opts = [context: context, allow: [concurrency: SetLimit]]

    {:ok, server} =
      Jido.start_agent(jido, Watcher,
        id: unique_id("queue"),
        plugin_runtime_options: [{Jido.Plugin.Regulator, opts}]
      )

    :ok = Jido.AgentServer.await_ready(server)
    monitor = Process.monitor(server)
    eventually(fn -> report(server).repairs == 1 end, timeout: 5000)
    assert Agent.get(queue, & &1) == 8

    Agent.update(queue, fn _ -> :unavailable end)
    eventually(fn -> report(server).last.status == :unknown end, timeout: 5000)
    assert Agent.get(queue, & &1) == :unavailable

    Agent.update(queue, fn _ -> 16 end)
    eventually(fn -> report(server).repairs == 2 end, timeout: 5000)
    assert Agent.get(queue, & &1) == 8
    assert report(server).attempts == 2

    :ok = Jido.stop_agent(jido, server)
    assert_receive {:DOWN, ^monitor, :process, ^server, _}, 5000
    :ok = stop_supervised(Agent)
    refute Process.alive?(queue)
  end

  defp report(server), do: Jido.AgentServer.snapshot(server).agent.state.regulator.controls.concurrency
end
