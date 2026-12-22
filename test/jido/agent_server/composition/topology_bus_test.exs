defmodule Jido.AgentServer.Composition.TopologyBusTest do
  use Jido.Test.Case, async: false

  alias Jido.AgentServer, as: Server

  defmodule Notifier do
    use Jido.Agent, name: "topology_bus_notifier"

    state do
      schema Jido.Joi.object(%{sent: Jido.Joi.integer() |> Jido.Joi.default(0)})
    end

    routes do
      route "order.shipped" do
        action _input, context: context do
          {:ok, %{context.agent_state | sent: context.agent_state.sent + 1}}
        end
      end
    end
  end

  defmodule Dispatch do
    use Jido.Agent, name: "topology_bus_dispatch", plugins: [Jido.Plugin.Bus.DSL]

    state do
      schema Jido.Joi.object(%{echoed: Jido.Joi.integer() |> Jido.Joi.default(0)})
    end

    routes do
      signal_source "/test/topology-bus"

      route "order.ship", as: :ship do
        action %{order_id: order_id},
          schema: Jido.Joi.object(%{order_id: Jido.Joi.string()}),
          context: context do
          shipped = Jido.Signal.new!("order.shipped", %{order_id: order_id}, source: "/test/topology-bus")
          {:ok, context.agent_state, [Jido.Agent.Directive.emit(shipped)]}
        end
      end

      route "order.shipped" do
        action _input, context: context do
          {:ok, %{context.agent_state | echoed: context.agent_state.echoed + 1}}
        end
      end
    end

    signal_bus do
      name :shipments
    end

    topology do
      agent :notifiers, Notifier do
        count 2
      end

      connections do
        connect "order.shipped", from: :root, to: bus(:shipments)
        connect "order.shipped", from: bus(:shipments), to: :notifiers, delivery: :broadcast
        connect "order.shipped", from: bus(:shipments), to: :root
      end
    end
  end

  test "a root output published to a local Bus reaches every member slot and the root", c do
    id = unique_id("topology-bus")
    assert {:ok, root} = Jido.start_agent(c.jido, Dispatch, id: id)
    assert :ok = Server.await_ready(root)

    notifiers =
      for {agent_id, pid} <- Jido.list_agents(c.jido),
          String.starts_with?(agent_id, id <> "/$topology/notifiers/"),
          do: pid

    assert [_, _] = notifiers

    assert {:ok, %Server.TurnResult{status: :committed}} =
             Server.call(root, Dispatch.ship_signal!(%{order_id: "ord-1"}))

    eventually(fn -> Enum.all?(notifiers, &(Server.snapshot(&1).agent.state.sent == 1)) end, timeout: 2_000)
    eventually(fn -> Server.snapshot(root).agent.state.echoed == 1 end, timeout: 2_000)

    bus = bus_pid(root)
    monitor = Process.monitor(bus)
    assert :ok = Jido.stop_agent(c.jido, root)
    assert_receive {:DOWN, ^monitor, :process, ^bus, _reason}, 2_000
  end

  defp bus_pid(root) do
    {:parent, activation} = Process.info(root, :parent)

    activation
    |> Supervisor.which_children()
    |> Enum.find_value(fn
      {{:topology_bus, :shipments}, bridge, _type, _modules} -> :sys.get_state(bridge).bus
      _child -> nil
    end)
  end
end
