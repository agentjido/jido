defmodule Jido.Plugin.Bus.ReceiptTest do
  use Jido.Test.Case, async: true
  use Covenant.Case, component: "jido.plugin.bus", async: true

  alias Jido.{AgentServer, Persistence, Signal}
  alias Jido.Plugin.Bus.ReceiptClient, as: Client
  alias Jido.Signal.Bus

  defmodule Counter do
    use Jido.Plugin

    @impl true
    def state_spec(_), do: {:turns, Jido.Joi.integer() |> Jido.Joi.default(0)}

    @impl true
    def reduce(%{admission_token: nil, plugin_state: turns}, _), do: {:ok, turns + 1}

    @impl true
    def before_commit(_, _, _), do: :ok
  end

  defmodule Recorder do
    use Jido.Agent,
      name: "bus_receipt_recorder",
      plugins: [
        {Client,
         %{
           bus: :records,
           durable: "reader",
           path: "item",
           start_from: :origin,
           retry_delay_ms: 10
         }},
        Counter
      ]

    state do
      schema Jido.Joi.object(%{
               values: Jido.Joi.list(Jido.Joi.integer()) |> Jido.Joi.default([])
             })
    end

    routes do
      route "item" do
        action params, schema: Jido.Joi.map(), context: ctx do
          value = params.value
          state = ctx.agent_state

          if observer = params[:observer] do
            send(observer, {:started, self()})

            receive do
              :finish -> :ok
            after
              5_000 -> raise "test did not release action"
            end
          end

          case value do
            -1 -> {:error, :refused}
            _ -> {:ok, %{state | values: [value | state.values]}}
          end
        end
      end
    end
  end

  setup %{jido: jido} do
    bus = start_supervised!({Bus, name: :records, jido: jido})
    %{bus: bus}
  end

  defp item(n), do: Signal.new!("item", %{value: n}, source: "/producer")

  defp start(jido, agent, opts \\ []) do
    {:ok, server} = Jido.start_agent(jido, agent, plugin_runtime_options: [{Client, opts}])
    :ok = AgentServer.await_ready(server)
    server
  end

  defp pending(server, stage) do
    pid = Jido.Test.AgentServer.Assertions.plugin(server, Client).pid

    eventually(fn ->
      match?(%{pending: %{stage: ^stage}, retry_timer: timer} when is_reference(timer), :sys.get_state(pid))
    end)
  end

  # The commit event runs synchronously before the caller receives its Turn result.
  def detach(_, _, %{agent_id: id}, {id, bus, parent}) do
    send(parent, {:detached, Bus.unsubscribe(bus, "reader")})
  end

  def detach(_, _, _, _), do: :ok

  @tag obligation: ["jido.plugin.bus.I6", "jido.plugin.bus.I7"]
  test "restore after commit and before acknowledgement skips only that record", %{jido: jido, bus: bus} do
    id = unique_id("lost-ack")
    server = start(jido, Recorder.instantiate!(id: id))
    key = make_ref()
    :ok = :telemetry.attach(key, [:jido, :agent_server, :commit], &__MODULE__.detach/4, {id, bus, self()})
    on_exit(fn -> :telemetry.detach(key) end)

    first = item(0)
    {:ok, [one, two, three]} = Bus.publish(bus, [first, first, item(2)])
    assert_receive {:detached, :ok}, 2_000
    :ok = :telemetry.detach(key)
    pending(server, :ack)
    {:ok, snapshot} = AgentServer.stop(server)
    assert snapshot.agent.state.values == [0]
    assert snapshot.agent.state.bus_receipt.record_id == one.id
    assert one.id != two.id
    assert one.signal == two.signal

    {:ok, checkpoint} = Persistence.snapshot(snapshot.agent)
    bytes = :erlang.term_to_binary(checkpoint)
    {:ok, restored} = Persistence.restore(:erlang.binary_to_term(bytes, [:safe]))
    replacement = start(jido, restored)
    eventually(fn -> AgentServer.snapshot(replacement).agent.state.values == [2, 0, 0] end)
    final = AgentServer.snapshot(replacement)
    assert final.agent_revision == 2
    assert final.agent.state.bus_receipt.cursor == three.cursor
    assert final.agent.state.bus_receipt.record_id == three.id
  end

  @tag obligation: ["jido.plugin.bus.I6", "jido.plugin.bus.I7"]
  test "neither Signal ID nor a cursor alone proves a delivery", %{jido: jido, bus: bus} do
    {:ok, [record]} = Bus.publish(bus, [item(1)])

    fields = [
      %{scope: nil},
      %{bus: :other},
      %{path: "**"},
      %{subscription: "other"},
      %{cursor: 2},
      %{record_id: Jido.Id.uuid7()},
      %{signal: item(1)},
      %{signal: put_in(record.signal.data.value, 2)}
    ]

    for change <- fields do
      id = unique_id("mismatch")

      receipt = %{
        bus: :records,
        scope: jido,
        subscription: id,
        path: "item",
        cursor: record.cursor,
        record_id: record.id,
        signal: record.signal
      }

      agent = Recorder.instantiate!(id: id, state: %{bus_receipt: Map.merge(receipt, change)})
      server = start(jido, agent, durable: id)
      eventually(fn -> AgentServer.snapshot(server).agent.state.bus_receipt === receipt end)
      assert AgentServer.snapshot(server).agent.state.values == [1]
    end
  end

  @tag obligation: ["jido.plugin.bus.I6", "jido.plugin.bus.I7"]
  test "a caller timeout during a running Action does not enqueue it again", %{jido: jido, bus: bus} do
    server = start(jido, Recorder.instantiate!(id: unique_id("slow")), timeout: 75, retry_delay_ms: 40)
    client = Jido.Test.AgentServer.Assertions.plugin(server, Client).pid
    slow = Signal.new!("item", %{value: 1, observer: self()}, source: "/producer")
    {:ok, _} = Bus.publish(bus, [slow, item(2)])
    assert_receive {:started, action}, 2_000
    # Wait for the actual call timeout and another retry while the Action is held.
    pending(server, :deliver)
    first = :sys.get_state(client).pending.token

    eventually(fn ->
      case :sys.get_state(client) do
        %{pending: %{token: token}, retry_timer: timer} -> token != first and is_reference(timer)
        _ -> false
      end
    end)

    assert %{work_state: :running, queue_depth: 0} = AgentServer.status(server)
    send(action, :finish)
    eventually(fn -> AgentServer.snapshot(server).agent.state.values == [2, 1] end)
    assert AgentServer.snapshot(server).agent_revision == 2
    refute_received {:started, _}
  end

  @tag obligation: ["jido.plugin.bus.I6", "jido.plugin.bus.I7"]
  test "failed Turns leave no receipt and Actions never have to copy delivery data", %{jido: jido, bus: bus} do
    {:ok, _} = Bus.publish(bus, [item(-1), item(0), item(1)])
    failed = start(jido, Recorder.instantiate!(id: unique_id("failed")), retry_delay_ms: 60_000)
    pending(failed, :deliver)
    assert %{bus_receipt: nil, values: []} = AgentServer.snapshot(failed).agent.state

    zero = start(jido, Recorder.instantiate!(id: unique_id("zero")), durable: "zero", start_from: 1)
    eventually(fn -> AgentServer.snapshot(zero).agent.state.values == [1, 0] end)
    assert %{turns: 2, bus_receipt: %{cursor: 3}} = AgentServer.snapshot(zero).agent.state
  end

  @tag obligation: "jido.plugin.bus.I3"
  test "invalid options fail before subscription" do
    for opts <- [[bus: :records], [bus: self(), durable: "d"], [bus: :records, durable: "d", receipt_field: :typo]] do
      assert {:error, _} = Jido.Plugin.Normalizer.normalize_all([{Client, opts}])
    end
  end

  @tag obligation: "jido.plugin.bus.I6"
  test "direct calls cannot fabricate a receipt or consume a live attempt", %{jido: jido} do
    server = start(jido, Recorder.instantiate!(id: unique_id("claims")))
    fake = Signal.new!("item", %{value: 8, bus_receipt: %{cursor: 1}}, source: "/producer")
    assert {:ok, %{status: :committed}} = AgentServer.call(server, fake)
    assert {:ok, %{status: :failed}} = AgentServer.call(server, fake, context: %{bus_attempt: "forged"})
    assert %{turns: 1, values: [8], bus_receipt: nil} = AgentServer.snapshot(server).agent.state
  end
end
