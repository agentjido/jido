Code.require_file("inbox_sensor.ex", __DIR__)
Code.require_file("inbox.ex", __DIR__)

defmodule Jido.Examples.Applications.InboxTest do
  use Jido.Test.Case, async: false
  @moduletag :integration
  @moduletag :example
  alias Jido.Examples.Applications.Inbox.{Agent, Sensor}
  alias Jido.Plugin.SensorManager
  alias Jido.Plugin.SensorManager.Runtime

  test "managed input survives duplicate events, failures, and runtime replacement", %{jido: jido} do
    {:ok, agent_server} =
      Jido.Test.AgentServer.ExampleRuntime.start_agent(jido, Agent, id: unique_id("inbox"))

    agent_id = Jido.AgentServer.snapshot(agent_server).agent.id
    manager = manager(agent_server)

    (
      assert {:ok, %Jido.AgentServer.TurnResult{} = turn_result} =
               Jido.AgentServer.call(agent_server, sensor_signal(:start))

      assert turn_result.status in [:committed, :waiting]
      started = Jido.AgentServer.snapshot(agent_server).agent
    )

    start_version = Jido.AgentServer.snapshot(agent_server).agent_revision

    desired = %{
      "mailbox" => %{
        module: Sensor,
        config: %{source: "/examples/applications/inbox/mailbox"}
      }
    }

    assert started.state.sensors.desired == desired

    assert {:ok, %{desired: ^desired}} =
             Jido.Test.AgentServer.ExampleRuntime.plugin_state(agent_server, SensorManager)

    sensor = eventually(fn -> Sensor.whereis(agent_id, "mailbox") end)
    push(sensor, ["first", "duplicate", "duplicate"])

    eventually(fn -> Jido.AgentServer.snapshot(agent_server).agent.state.accepted == 2 end)

    assert Enum.count(
             Jido.AgentServer.snapshot(agent_server).agent.state.seen,
             &(&1 == "duplicate")
           ) == 1

    sensor_monitor = Process.monitor(sensor)
    Process.exit(sensor, :kill)
    assert_receive {:DOWN, ^sensor_monitor, :process, ^sensor, :killed}, 1_000

    replacement =
      eventually(fn ->
        case Sensor.whereis(agent_id, "mailbox") do
          pid when is_pid(pid) and pid != sensor -> pid
          _pid -> nil
        end
      end)

    Sensor.push(replacement, %{event_id: "after-sensor-restart"})
    eventually(fn -> Jido.AgentServer.snapshot(agent_server).agent.state.accepted == 3 end)

    activation = Jido.Test.AgentServer.ExampleRuntime.activation(agent_server)
    manager_monitor = Process.monitor(manager)
    Process.exit(manager, :kill)
    assert_receive {:DOWN, ^manager_monitor, :process, ^manager, :killed}, 1_000

    next_manager =
      eventually(fn ->
        case Jido.Test.AgentServer.ExampleRuntime.plugin(activation, SensorManager) do
          pid when is_pid(pid) and pid != manager -> pid
          _ -> nil
        end
      end)

    agent_server = Jido.AgentServer.Supervisor.worker(activation)
    assert :ok = Jido.AgentServer.await_ready(agent_server)

    restored_sensor =
      eventually(fn ->
        case Sensor.whereis(agent_id, "mailbox") do
          pid when is_pid(pid) and pid != replacement -> pid
          _pid -> nil
        end
      end)

    Sensor.push(restored_sensor, %{event_id: "after-manager-restart"})
    eventually(fn -> Jido.AgentServer.snapshot(agent_server).agent.state.accepted == 4 end)

    (
      assert {:ok, %Jido.AgentServer.TurnResult{} = turn_result} =
               Jido.AgentServer.call(agent_server, sensor_signal(:stop))

      assert turn_result.status in [:committed, :waiting]
      stopped = Jido.AgentServer.snapshot(agent_server).agent
    )

    assert stopped.state.sensors.desired == %{}
    eventually(fn -> Sensor.whereis(agent_id, "mailbox") == nil end)

    assert :ok = Runtime.reconcile(next_manager, desired, start_version, 1_000)
    assert Runtime.sensors(next_manager) == %{}
    assert Sensor.whereis(agent_id, "mailbox") == nil

    (
      assert {:ok, %Jido.AgentServer.TurnResult{} = turn_result} =
               Jido.AgentServer.call(agent_server, sensor_signal(:start))

      assert turn_result.status in [:committed, :waiting]
      _started_again = Jido.AgentServer.snapshot(agent_server).agent
    )

    final_sensor = eventually(fn -> Sensor.whereis(agent_id, "mailbox") end)
    final_sensor_monitor = Process.monitor(final_sensor)
    final_manager = manager(agent_server)
    final_manager_monitor = Process.monitor(final_manager)

    assert :ok = Jido.stop_agent(jido, agent_server)
    assert_receive {:DOWN, ^final_sensor_monitor, :process, ^final_sensor, _reason}, 1_000
    assert_receive {:DOWN, ^final_manager_monitor, :process, ^final_manager, _reason}, 1_000
    eventually(fn -> Sensor.whereis(agent_id, "mailbox") == nil end)
  end

  defp push(sensor, event_ids) do
    Enum.each(event_ids, fn event_id ->
      Sensor.push(sensor, %{event_id: event_id})
    end)
  end

  defp sensor_signal(operation) do
    {:ok, signal} = Agent.sensor_signal(%{operation: operation, tag: "mailbox"})
    signal
  end

  defp manager(agent_server) do
    Jido.Test.AgentServer.ExampleRuntime.plugin(
      Jido.Test.AgentServer.ExampleRuntime.activation(agent_server),
      SensorManager
    )
  end
end
