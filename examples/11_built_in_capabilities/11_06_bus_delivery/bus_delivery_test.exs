Code.require_file("bus_delivery.ex", __DIR__)

defmodule Jido.Test.Examples.Runtime.BusDeliveryFixture do
  @moduledoc false

  use Jido.Agent,
    name: "test_bus_delivery",
    plugins: [
      {Jido.Plugin.Bus.Manager, %{name: :example_commands}},
      {Jido.Plugin.Bus.Client,
       %{
         bus: :example_commands,
         path: "examples.runtime.bus_delivery.**",
         durable: "test-consumer",
         start_from: :origin,
         retry_delay_ms: 10
       }}
    ]

  state do
    schema Zoi.object(
             %{
               seen: Zoi.list(Zoi.string()) |> Zoi.default([]),
               values: Zoi.list(Zoi.integer()) |> Zoi.default([])
             },
             unrecognized_keys: :preserve
           )
  end

  routes do
    signal_source "/test/bus_delivery"

    route "examples.runtime.bus_delivery.record", as: :record do
      action %{value: value},
        schema: Zoi.object(%{value: Zoi.integer()}, unrecognized_keys: :preserve),
        context: context do
        context.plugin_inputs[Jido.Test.Agent.FeatureObserver].runtime.on_delivery.(%{
          value: value
        })

        state = context.agent_state

        if context.signal.id in state.seen do
          {:ok, state}
        else
          {:ok,
           %{
             state
             | seen: state.seen ++ [context.signal.id],
               values: state.values ++ [value]
           }}
        end
      end
    end
  end
end

defmodule Jido.Examples.Runtime.BusDeliveryTest do
  use Jido.Test.Agent.FeatureSDKCase
  @moduletag :integration

  @moduletag group: :runtime
  alias Jido.Examples.BusDelivery
  alias Jido.Plugin.Bus.{Client, Manager}
  alias Jido.Signal.Bus
  alias Jido.Test.Examples.Runtime.BusDeliveryFixture

  test "durable delivery waits for a commit before it sends the next record", %{jido: jido} do
    {:ok, agent} =
      Jido.Test.AgentServer.ExampleRuntime.start_agent(jido, observed(BusDeliveryFixture, :on_delivery),
        id: unique_id("bus-observer")
      )

    bus = owned_bus(jido, agent)

    {:ok, command_signal_1} = BusDeliveryFixture.record_signal(%{value: 1})
    {:ok, command_signal_2} = BusDeliveryFixture.record_signal(%{value: 2})

    assert {:ok, [_, _]} =
             Bus.publish(bus, [command_signal_1, command_signal_2])

    assert_receive {:feature_work, first, %{value: 1}}, 1000
    assert state(agent).values == []
    assert Jido.AgentServer.snapshot(agent).agent_revision == 0
    refute_received {:feature_work, _, %{value: 2}}
    send(first, :release)
    assert_receive {:feature_work, second, %{value: 2}}, 1000
    assert state(agent).values == [1]
    send(second, :release)
    eventually(fn -> state(agent).values == [1, 2] end)
    assert Jido.AgentServer.snapshot(agent).agent_revision == 2
  end

  test "a failed Turn retries the same record before later input", %{jido: jido} do
    {:ok, agent} =
      Jido.Test.AgentServer.ExampleRuntime.start_agent(jido, observed(BusDeliveryFixture, :on_delivery),
        id: unique_id("bus-observer")
      )

    bus = owned_bus(jido, agent)

    {:ok, command_signal_3} = BusDeliveryFixture.record_signal(%{value: 3})
    {:ok, command_signal_4} = BusDeliveryFixture.record_signal(%{value: 4})

    assert {:ok, [_, _]} =
             Bus.publish(bus, [command_signal_3, command_signal_4])

    assert_receive {:feature_work, first, %{value: 3}}, 1000
    send(first, :fail)
    assert_receive {:feature_work, retry, %{value: 3}}, 1000
    assert state(agent).values == []
    assert Jido.AgentServer.snapshot(agent).agent_revision == 0
    send(retry, :release)
    assert_receive {:feature_work, next, %{value: 4}}, 1000
    send(next, :release)
    eventually(fn -> state(agent).values == [3, 4] end)
  end

  test "a restarted Client resumes the subscription and duplicate IDs keep one value", %{
    jido: jido
  } do
    agent = start_agent!(jido, BusDelivery)
    bus = owned_bus(jido, agent)
    {:ok, event} = BusDelivery.record_signal(%{value: 7})
    assert {:ok, [_]} = Bus.publish(bus, [event])
    eventually(fn -> state(agent).values == ~c"\a" end)
    activation = Jido.Test.AgentServer.ExampleRuntime.activation(agent)
    old = Jido.Test.AgentServer.ExampleRuntime.plugin(Jido.Test.AgentServer.ExampleRuntime.activation(agent), Client)
    Process.exit(old, :kill)

    eventually(fn ->
      runtime = Jido.Test.AgentServer.ExampleRuntime.plugin(activation, Client)
      is_pid(runtime) and runtime != old
    end)

    agent = Jido.AgentServer.Supervisor.worker(activation)
    assert :ok = Jido.AgentServer.await_ready(agent)
    bus = owned_bus(jido, agent)

    {:ok, command_signal_5} = BusDelivery.record_signal(%{value: 9})

    assert {:ok, [_, _]} =
             Bus.publish(bus, [event, command_signal_5])

    eventually(fn -> state(agent).values == ~c"\a\t" end)
    assert length(state(agent).seen) == 2
    # Duplicate acknowledgement is a successful unchanged-state Turn.
    assert Jido.AgentServer.snapshot(agent).agent_revision >= 3
  end

  test "normal input outside the subscription path does not enter the Agent", %{jido: jido} do
    agent = start_agent!(jido, BusDelivery)
    bus = owned_bus(jido, agent)

    {:ok, command_signal_6} = BusDelivery.record_signal(%{value: 5})

    assert {:ok, [_, _]} =
             Bus.publish(bus, [signal("unrelated.record", %{value: 100}), command_signal_6])

    eventually(fn -> state(agent).values == [5] end)
    assert Jido.AgentServer.snapshot(agent).agent_revision == 1
    activation = Jido.Test.AgentServer.ExampleRuntime.activation(agent)
    client = Jido.Test.AgentServer.ExampleRuntime.plugin(activation, Client)
    manager = Jido.Test.AgentServer.ExampleRuntime.plugin(activation, Manager)
    client_ref = Process.monitor(client)
    manager_ref = Process.monitor(manager)
    assert :ok = Jido.stop_agent(jido, agent)
    assert_receive {:DOWN, ^client_ref, :process, ^client, _}, 1000
    assert_receive {:DOWN, ^manager_ref, :process, ^manager, _}, 1000
    eventually(fn -> Bus.whereis(:example_commands, jido: jido) == {:error, :not_found} end)
  end

  defp owned_bus(jido, agent) do
    assert :ok = Jido.AgentServer.await_ready(agent)
    assert {:ok, bus} = Bus.whereis(:example_commands, jido: jido)

    activation = Jido.Test.AgentServer.ExampleRuntime.activation(agent)
    client = Jido.Test.AgentServer.ExampleRuntime.plugin(activation, Client)
    assert is_pid(client)
    bus
  end
end
