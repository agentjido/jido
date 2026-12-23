defmodule Jido.BehaviorTree.TelemetryTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Jido.BehaviorTree.{Agent, Node, Tick, Tree}
  alias Jido.BehaviorTree.Test.Nodes.{ErrorNode, SimpleNode}

  test "events/0 exposes expected node telemetry events" do
    assert [:jido, :bt, :node, :tick, :start] in Jido.BehaviorTree.Telemetry.events()
    assert [:jido, :bt, :node, :tick, :stop] in Jido.BehaviorTree.Telemetry.events()
    assert [:jido, :bt, :node, :tick, :exception] in Jido.BehaviorTree.Telemetry.events()
  end

  test "metrics/0 returns telemetry metric definitions" do
    metrics = Jido.BehaviorTree.Telemetry.metrics()
    assert is_list(metrics)
    assert [_ | _] = metrics
  end

  test "child_spec/1 returns a valid worker spec" do
    child_spec = Jido.BehaviorTree.Telemetry.child_spec([])

    assert child_spec.id == Jido.BehaviorTree.Telemetry
    assert child_spec.type == :worker
    assert match?({Jido.BehaviorTree.Telemetry, :start_link, [[]]}, child_spec.start)
  end

  test "node tick emits start and stop telemetry with metadata" do
    handler_id = "bt-telemetry-start-stop-#{System.unique_integer([:positive])}"
    attach_handler(handler_id, [[:jido, :bt, :node, :tick, :start], [:jido, :bt, :node, :tick, :stop]])

    tick = Tick.new()
    _result = Node.execute_tick(SimpleNode.new("telemetry"), tick)

    assert_receive {:telemetry_event, [:jido, :bt, :node, :tick, :start], start_measurements, start_metadata}
    assert is_integer(start_measurements.system_time)
    assert start_metadata.node == SimpleNode
    assert start_metadata.sequence == 0

    assert_receive {:telemetry_event, [:jido, :bt, :node, :tick, :stop], stop_measurements, stop_metadata}
    assert is_integer(stop_measurements.duration)
    assert stop_metadata.node == SimpleNode
    assert stop_metadata.sequence == 0

    :telemetry.detach(handler_id)
  end

  test "agent ticks propagate increasing sequence metadata to node telemetry" do
    handler_id = "bt-telemetry-agent-seq-#{System.unique_integer([:positive])}"
    attach_handler(handler_id, [[:jido, :bt, :node, :tick, :stop]])

    tree = Tree.new(SimpleNode.new("agent sequence"))
    {:ok, agent} = Agent.start_link(tree: tree, mode: :manual)

    assert :success == Agent.tick(agent)
    assert :success == Agent.tick(agent)

    assert_receive {:telemetry_event, [:jido, :bt, :node, :tick, :stop], _m1, md1}
    assert_receive {:telemetry_event, [:jido, :bt, :node, :tick, :stop], _m2, md2}

    assert [md1.sequence, md2.sequence] == [0, 1]

    :telemetry.detach(handler_id)
    GenServer.stop(agent)
  end

  test "node tick emits stop event with error status for node errors" do
    handler_id = "bt-telemetry-error-#{System.unique_integer([:positive])}"
    attach_handler(handler_id, [[:jido, :bt, :node, :tick, :stop]])

    tick = Tick.new()
    _result = Node.execute_tick(ErrorNode.new("telemetry error"), tick)

    assert_receive {:telemetry_event, [:jido, :bt, :node, :tick, :stop], stop_measurements, stop_metadata}
    assert is_integer(stop_measurements.duration)
    assert match?({:error, _}, stop_metadata.status)
    assert stop_metadata.node == ErrorNode

    :telemetry.detach(handler_id)
  end

  test "the started handler logs each node event and stops logging once it is stopped" do
    start_supervised!(Jido.BehaviorTree.Telemetry)
    metadata = %{agent_id: "bt-agent", plugin: :plugin, node: SimpleNode, sequence: 3}

    log =
      capture_log([level: :debug], fn ->
        emit_all(metadata)
      end)

    for message <- [
          "[BT] Node tick started",
          "[BT] Node tick completed",
          "[BT] Node tick failed",
          "[BT] Node halt started",
          "[BT] Node halt completed",
          "[BT] Node halt failed"
        ] do
      assert log =~ message
    end

    warnings = capture_log([level: :warning], fn -> emit_all(metadata) end)
    assert warnings =~ "[BT] Node tick failed"
    assert warnings =~ "[BT] Node halt failed"
    refute warnings =~ "[BT] Node tick completed"

    stop_supervised!(Jido.BehaviorTree.Telemetry)
    refute Enum.any?(:telemetry.list_handlers([:jido, :bt]), &(&1.id == "jido-behaviortree-telemetry"))
    assert capture_log([level: :debug], fn -> emit_all(metadata) end) == ""
  end

  test "an abnormal exit of a linked process stops the handler, and a normal exit does not" do
    pid = start_supervised!(Supervisor.child_spec(Jido.BehaviorTree.Telemetry, restart: :temporary))
    ref = Process.monitor(pid)

    {linked, linked_ref} = spawn_monitor(fn -> Process.link(pid) end)
    assert_receive {:DOWN, ^linked_ref, :process, ^linked, :normal}

    assert capture_log(fn ->
             send(pid, :stray)
             :sys.get_state(pid)
           end) =~ "received unexpected message in handle_info/2: :stray"

    assert Process.alive?(pid)

    spawn(fn ->
      Process.link(pid)
      exit(:boom)
    end)

    assert_receive {:DOWN, ^ref, :process, ^pid, :boom}
    refute Enum.any?(:telemetry.list_handlers([:jido, :bt]), &(&1.id == "jido-behaviortree-telemetry"))
  end

  test "log_level false silences the handler" do
    metadata = %{node: SimpleNode, sequence: 1}
    Application.put_env(:jido, :behavior_tree_telemetry, log_level: false)
    on_exit(fn -> Application.delete_env(:jido, :behavior_tree_telemetry) end)

    log =
      capture_log([level: :debug], fn ->
        for event <- Jido.BehaviorTree.Telemetry.events() do
          Jido.BehaviorTree.Telemetry.handle_event(event, %{duration: 10}, Map.put(metadata, :error, :boom), %{})
        end
      end)

    assert log == ""
  end

  defp emit_all(metadata) do
    for event <- Jido.BehaviorTree.Telemetry.events() do
      :telemetry.execute(event, %{duration: 5_000}, Map.put(metadata, :error, :boom))
    end
  end

  defp attach_handler(handler_id, events) do
    test_pid = self()

    :ok =
      :telemetry.attach_many(
        handler_id,
        events,
        fn event, measurements, metadata, pid ->
          send(pid, {:telemetry_event, event, measurements, metadata})
        end,
        test_pid
      )
  end
end
