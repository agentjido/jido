defmodule Jido.Plugin.RegulatorTest do
  use Covenant.Case, component: "jido.plugin.regulator", async: true

  import Jido.Test.Eventually
  alias Jido.{AgentServer, Joi, Regulator, Signal}
  alias Jido.Plugin.Regulator, as: Plugin
  alias Jido.Test.AgentServer.Registry

  defmodule Read do
    use Jido.Action,
      name: "read_limit",
      schema: Joi.object(%{limit: Joi.integer()}, unrecognized_keys: :error)

    @impl true
    def run(%{limit: limit}, %{store: store}) do
      Agent.get_and_update(store, fn state ->
        reading =
          case state.value do
            n when is_integer(n) -> {:ok, %{compliant: n <= limit, evidence: %{actual: n}}}
            response -> response
          end

        {reading, %{state | reads: state.reads + 1}}
      end)
    end
  end

  defmodule Write do
    use Jido.Action,
      name: "write_limit",
      schema: Joi.object(%{limit: Joi.integer()}, unrecognized_keys: :error)

    @impl true
    def run(%{limit: limit}, %{store: store, regulator: observed}) do
      Agent.get_and_update(store, fn state ->
        state = %{state | writes: state.writes + 1, observed: observed}

        case state.behavior do
          :conflict -> {{:error, :conflict}, %{state | value: 23}}
          :ignore -> {{:ok, %{}}, state}
          :lost -> {{:ok, %{}}, %{state | value: {:error, :offline}}}
          :no_evidence -> {{:ok, %{}}, %{state | value: {:ok, %{compliant: true}}}}
          :fail -> {{:error, :denied}, state}
          :apply -> {{:ok, %{}}, %{state | value: limit}}
        end
      end)
    end
  end

  defmodule ReadFlow do
    use Jido.Flow, name: "read_limit_flow", schema: Joi.object(%{limit: Joi.integer()})

    flow do
      step "read", action: Read, params: input()
      output result("read")
    end
  end

  defmodule WriteFlow do
    use Jido.Flow, name: "write_limit_flow", schema: Joi.object(%{limit: Joi.integer()})

    flow do
      step "write", action: Write, params: input()
      output result("write")
    end
  end

  defmodule QueueControls do
    use Jido.Regulator
    every 50
    mode :enforce

    control :limit do
      check ReadFlow
      fix WriteFlow
      params limit: 8
    end
  end

  defmodule Watcher do
    use Jido.Agent, name: "queue_watcher", plugins: [Plugin]
    regulate QueueControls
  end

  defmodule Reject do
    use Jido.Plugin

    @impl true
    def state_spec(_opts), do: {:gate, Joi.boolean() |> Joi.default(false)}

    @impl true
    def reduce(reduction, _opts), do: {:ok, reduction.plugin_state}

    @impl true
    def before_commit(_, _, _), do: {:error, :rejected}
  end

  defmodule Blocked do
    use Jido.Agent, name: "blocked_watcher", plugins: [Plugin, Reject]
    regulate QueueControls
  end

  defmodule Observer do
    use Jido.Agent, name: "queue_observer", plugins: [Plugin]

    regulate do
      every 50

      control :limit do
        check Read
        fix Write
        params limit: 8
      end
    end
  end

  defmodule SlowRead do
    use Jido.Action, name: "slow_regulator_read"
    @impl true
    def run(_, %{observer: observer}) do
      send(observer, :checking)
      Jido.Test.Case.await_cancellation(observer)
    end
  end

  defmodule SlowPack do
    use Jido.Agent, name: "slow_pack", plugins: [Plugin]

    regulate do
      every 60_000

      control :limit do
        check Read
        params limit: 8
      end

      control :slow do
        check SlowRead
      end
    end
  end

  defmodule Once do
    use Jido.Regulator
    mode :enforce

    control :limit do
      check Read
      fix Write
      params limit: 8
    end
  end

  defmodule ReadOnly do
    use Jido.Regulator
    mode :enforce

    control :capacity do
      check ReadFlow
      params limit: 20
    end

    control :limit do
      check Read
      params limit: 8
    end
  end

  setup do
    store = start_supervised!({Agent, fn -> %{value: 14, reads: 0, writes: 0, behavior: :apply, observed: nil} end})
    %{store: store}
  end

  @tag obligation: "jido.plugin.regulator.I4"
  test "a backward clock step does not suppress the next scheduled check" do
    now = DateTime.utc_now()
    tick = Signal.new!("jido.regulator.tick", %{}, source: "/jido/regulator")
    {:ok, signal} = Jido.Plugin.Timer.occurrence_signal(tick, "slow", :heartbeat, 0, now)

    runtime =
      start_supervised!(
        Supervisor.child_spec({Agent, fn -> {nil, {1, %{}, DateTime.add(now, 3600)}} end}, id: :runtime)
      )

    admission = %{signal: signal, plugin_state: %{pending: false, ticks: 1}}
    assert {:ok, nil} = Plugin.admit(runtime, admission, [])
  end

  @tag obligation: "jido.plugin.regulator.I4"
  test "a short batch cannot start a fix without time for verification", %{store: store} do
    config = Once.__regulator__()
    opts = [context: %{store: store}, allow: [limit: Write]]
    deadline = System.monotonic_time(:millisecond) + 2_500

    assert %{limit: %{last: %{status: :drift, limited: true}, attempts: 0}} =
             Jido.Regulator.Evaluation.run(config, %{}, opts, deadline)

    assert data(store).writes == 0
  end

  @tag obligation: "jido.plugin.regulator.I4"
  test "a slow check retains earlier results and skips ticks queued during the batch", %{store: store} do
    start_supervised!({Jido, name: SlowPack})

    {:ok, server} =
      Jido.start_agent(SlowPack, SlowPack,
        id: "slow",
        directive_timeout: 800,
        plugin_runtime_options: [{Plugin, context: %{store: store, observer: self()}}]
      )

    :ok = AgentServer.await_ready(server)
    tick = Signal.new!("jido.regulator.tick", %{}, source: "/jido/regulator")
    assert :ok = AgentServer.cast(server, tick)
    assert_receive :checking, 5000
    {:ok, stale} = Jido.Plugin.Timer.occurrence_signal(tick, "slow", :heartbeat, 0, DateTime.utc_now())
    assert {:ok, _} = AgentServer.call(server, stale)
    await(server, &(&1.last.status == :drift))
    assert status(server).controls.slow.last.status == :unknown
    assert status(server).ticks == 1
    assert data(store).reads == 1
  end

  @tag obligation: "jido.plugin.regulator.I1"
  test "pack and inline declarations lower to plain data and exactly one Timer" do
    assert [%{provider: Plugin, data: config}, %{provider: Jido.Plugin.Timer}] = Watcher.definition().plugins
    assert config == QueueControls.__regulator__()
    assert config.mode == :enforce
    definition = Watcher.definition()
    registry = Registry.for(definition)
    assert {:ok, json} = Registry.encode_json(definition, registry)
    assert {:ok, ^definition} = Registry.decode_json(json, registry)

    assert [%{check: ReadFlow, fix: WriteFlow, params: %{limit: 8}}] = config.controls

    assert [%{data: inline}, _] = Observer.definition().plugins
    assert inline.mode == :observe
    assert inline.controls == Once.__regulator__().controls
    assert Map.keys(Watcher.instantiate!(id: "test").state.timer.every) == [:heartbeat]
    assert {:error, _} = Plugin.normalize(%{config | controls: config.controls ++ config.controls})
    assert {:error, _} = Plugin.normalize(Map.put(config, :allow, limit: WriteFlow))
    assert {:error, _} = Plugin.normalize(%{config | mode: :invalid})
    assert {:error, _} = Plugin.normalize(%{config | controls: [%{name: :bad, check: Read, params: [mode: :enforce]}]})
    assert {:error, _} = Plugin.normalize(%{config | controls: [%{name: :bad, check: Read, params: [a: 1, a: 2]}]})

    assert {:error, _} =
             Plugin.verify(%{config | controls: [%{hd(config.controls) | check: String}]}, Watcher.definition())
  end

  @tag obligation: "jido.plugin.regulator.I1"
  test "a separate Timer declaration fails before activation" do
    assert_raise ArgumentError, ~r/regulate installs Jido.Plugin.Timer/, fn ->
      defmodule DuplicateTimer do
        use Jido.Agent, name: "duplicate_timer", plugins: [Plugin, Jido.Plugin.Timer]
        regulate QueueControls
      end
    end
  end

  @tag obligation: "jido.plugin.regulator.I2"
  test "missing, malformed, uncertain or effectful evidence cannot trigger a fix", %{store: store} do
    bad_readings = [
      {:error, :unavailable},
      {:ok, %{}},
      {:ok, %{compliant: nil}},
      {:ok, %{compliant: "false", evidence: %{actual: 12}}},
      {:ok, %{compliant: false, evidence: nil}},
      {:ok, %{compliant: false, evidence: %{}}},
      {:ok, %{compliant: false, evidence: %{actual: nil}}},
      {:ok, %{compliant: false, evidence: %{actual: :unknown}}},
      {:ok, %{compliant: false, evidence: %{observations: [%{actual: :unknown}]}}},
      {:ok, %{compliant: false, evidence: %{range: {1, nil}}}},
      {:ok, %{compliant: false, evidence: %{owner: self()}}},
      {:ok, %{compliant: false, evidence: %{actual: 12}, guidance: 5}},
      {:ok, %{compliant: false, evidence: %{actual: 12}}, [Jido.Plugin.Timer.cancel(:heartbeat)]}
    ]

    for reading <- bad_readings do
      put_value(store, reading)
      assert %{limit: %{status: :unknown}} = once(store)
    end

    put_value(store, {:ok, %{compliant: false, guidance: "Reduce concurrency"}})
    assert %{limit: %{status: :drift, guidance: "Reduce concurrency"}} = once(store)
    assert data(store).writes == 0
  end

  @tag obligation: "jido.plugin.regulator.I2"
  test "no fix or no host authority is read-only", %{store: store} do
    assert %{limit: %{status: :drift}, capacity: %{status: :met}} = Regulator.run(ReadOnly, context: %{store: store})
    assert %{limit: %{status: :drift}} = Regulator.run(Once, context: %{store: store, allow: [limit: Write]})

    assert_raise Jido.Error.ValidationError, fn ->
      Regulator.run(Once, context: %{store: store}, allow: [limit: WriteFlow])
    end

    assert data(store).writes == 0
  end

  @tag obligation: "jido.plugin.regulator.I3"
  test "a repair receives the observation, then a new read verifies the result", %{store: store} do
    assert %{limit: %{status: :repaired, verification: %{evidence: %{actual: 8}}}} = once(store)
    assert %{reads: 2, writes: 1, observed: %{compliant: false, evidence: %{actual: 14}}} = data(store)
    assert %{limit: %{status: :met}} = once(store)
    assert data(store).writes == 1
  end

  @tag obligation: "jido.plugin.regulator.I3"
  test "a write result alone never proves correction", %{store: store} do
    for {behavior, expected} <- [
          conflict: :conflict,
          ignore: :failed,
          fail: :failed,
          lost: :unverified,
          no_evidence: :unverified
        ] do
      Agent.update(store, &%{&1 | value: 13, behavior: behavior, reads: 0, writes: 0})
      assert %{limit: %{status: ^expected}} = once(store)
      assert %{reads: 2, writes: 1} = data(store)
    end
  end

  @tag obligation: "jido.plugin.regulator.I4"
  test "direct commands and failed commits never run the targets", %{store: store} do
    signal = Signal.new!("jido.regulator.tick", %{}, source: "/test")
    agent = Watcher.instantiate!(id: "offline")
    assert {:ok, candidate, [%Plugin.Update{}]} = Jido.Agent.cmd(agent, signal)
    assert candidate.state.regulator.pending

    server = start(Blocked, store, limit: WriteFlow)
    assert {:ok, %{status: :failed, error: :rejected}} = AgentServer.call(server, signal)
    assert status(server).ticks == 0
    assert %{reads: 0, writes: 0} = data(store)
  end

  @tag obligation: "jido.plugin.regulator.I4"
  test "missing evidence and effects from live checks do not authorize writes or cancel the Timer", %{store: store} do
    put_value(store, {:ok, %{compliant: false}})
    server = start(Watcher, store, limit: WriteFlow)
    await(server, &(&1.last.status == :drift))
    put_value(store, {:ok, %{compliant: false, evidence: %{actual: 14}}, [Jido.Plugin.Timer.cancel(:heartbeat)]})
    await(server, &(&1.last.status == :unknown))
    assert data(store).writes == 0
    put_value(store, 12)
    await(server, &(&1.repairs == 1))
    assert data(store).value == 8
  end

  @tag obligation: "jido.plugin.regulator.I4"
  test "real Timer ticks repair two regressions through Flow targets and bound further writes", %{store: store} do
    put_value(store, 6)
    server = start(Watcher, store, limit: WriteFlow)
    await(server, &(&1.last.status == :met))

    for {value, repairs} <- [{14, 1}, {21, 2}, {18, 3}] do
      put_value(store, value)
      await(server, &(&1.repairs == repairs))
      assert data(store).value == 8
      assert data(store).observed.evidence.actual == value
    end

    put_value(store, 19)
    await(server, &match?(%{last: %{limited: true}, attempts: 3}, &1))
    assert %{writes: 3, value: 19} = data(store)
    assert status(server).ticks >= 5
  end

  @tag obligation: "jido.plugin.regulator.I4"
  test "observe and missing authority stay read-only despite caller context", %{store: store} do
    observer = start(Observer, store, limit: Write)
    watcher = start(Watcher, store, [])
    tick = Signal.new!("jido.regulator.tick", %{}, source: "/external")

    assert {:ok, %{status: :committed}} =
             AgentServer.call(watcher, tick, context: %{allow: [limit: WriteFlow], mode: :enforce})

    forged = Signal.new!("jido.regulator.report", %{completed: %{limit: %{repairs: 99}}}, source: "/external")
    assert {:ok, %{status: :failed}} = AgentServer.call(watcher, forged)
    for server <- [observer, watcher], do: await(server, &(&1.last.status == :drift and &1.repairs == 0))
    assert data(store).writes == 0
  end

  @tag obligation: "jido.plugin.regulator.I4"
  test "live unknown reads and lost verification prevent repeated writes", %{store: store} do
    put_value(store, {:error, :offline})
    server = start(Watcher, store, limit: WriteFlow)
    await(server, &(&1.last.status == :unknown))
    assert data(store).writes == 0
    Agent.update(store, &%{&1 | value: 12, behavior: :lost})
    await(server, &(&1.paused and &1.attempts == 1))
    assert status(server).controls.limit.last_attempt == :unverified
    put_value(store, 14)
    await(server, &(&1.last.status == :drift and &1.paused))
    assert data(store).writes == 1
    put_value(store, 5)
    await(server, &(&1.last.status == :met and not &1.paused))
  end

  defp data(store), do: Agent.get(store, & &1)
  defp put_value(store, value), do: Agent.update(store, &%{&1 | value: value})
  defp once(store), do: Regulator.run(Once, context: %{store: store}, allow: [limit: Write])

  defp start(module, store, allow) do
    start_supervised!({Jido, name: module})
    opts = [context: %{store: store}, allow: allow]
    {:ok, server} = Jido.start_agent(module, module, id: "queue", plugin_runtime_options: [{Plugin, opts}])
    :ok = AgentServer.await_ready(server)
    server
  end

  defp status(server), do: AgentServer.snapshot(server).agent.state.regulator

  defp await(server, check) do
    eventually(
      fn ->
        control = status(server).controls.limit
        control.last && check.(control)
      end,
      timeout: 5000
    )
  end
end
