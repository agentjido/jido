defmodule Jido.AgentServer.PluginRuntime.RulesTest do
  use Jido.Test.Case, async: true
  use Covenant.Case, component: "jido.agent_server.plugin_runtime", async: true

  alias Jido.AgentServer
  alias Jido.AgentServer.{Plugin, TurnResult}
  alias Jido.AgentServer.Plugin.Callbacks
  alias Jido.Plugin.{Context, Init}
  alias Jido.Plugin.Context.Commit

  defmodule Effect do
    use Jido.Agent.Directive
    defstruct [:label]
  end

  defmodule Labels do
    use Jido.Plugin
    def state_spec(_), do: {:labels, Jido.Joi.list(Jido.Joi.string()) |> Jido.Joi.default([])}
    def directives(_), do: [Effect]

    def reduce(reduction, _) do
      labels = for %Effect{label: label} <- reduction.directives, do: label
      {:ok, reduction.plugin_state ++ labels}
    end
  end

  defmodule LabelAgent do
    use Jido.Agent, name: "label_agent", plugins: [Labels]

    state do
      schema Jido.Joi.object(%{events: Jido.Joi.list(Jido.Joi.any()) |> Jido.Joi.default([])})
    end

    routes do
      route "labels.add", Jido.Test.AgentServer.RuntimeFixtures.ReturnDirective
    end
  end

  defmodule NoRuntime do
    use Jido.Plugin
    def after_commit(_, _, _), do: :ok
  end

  defmodule CountValidator do
    use Jido.Plugin

    @impl true
    def state_spec(_opts), do: {:count, Jido.Joi.integer() |> Jido.Joi.default(0)}

    @impl true
    def admit(_, %{jido_persistence?: true, signal: signal}, _),
      do: {:ok, make_ref(), {:revalidate, signal.data.count}}

    @impl true
    def reduce(reduction, _opts), do: {:ok, reduction.signal.data.count}

    @impl true
    def before_commit(_, %Commit{jido_persistence?: true, candidate_state: %{count: count}}, _)
        when count in [1, 3],
        do: {:with_checkpoint, count}

    def before_commit(_runtime, %Commit{jido_persistence?: true, plugin_state: count}, _opts)
        when count <= 3,
        do: :ok

    def before_commit(_runtime, %Commit{jido_persistence?: true}, _opts),
      do: {:error, :count_above_limit}
  end

  defmodule CounterStore do
    alias Jido.Persistence.File

    defdelegate validate_options(opts), to: File
    defdelegate get(key, opts), to: File
    defdelegate compare_and_swap(key, expected, value, opts), to: File
    defdelegate delete(key, opts), to: File

    def commit_with({CountValidator, 1}, checkpoint, _opts), do: checkpoint.()
    def commit_with({CountValidator, 3}, _checkpoint, _opts), do: {:error, {:rejected, :stale_count}}
  end

  defmodule SelectNext do
    use Jido.Action, name: "counter_select_next"

    @impl true
    def run(_, _) do
      template = Jido.Instruction.template(:action, Jido.Test.AgentServer.RuntimeFixtures.ReturnDirective)
      {:ok, instruction} = Jido.Instruction.bind(template, %{}, %{})
      {:handoff, %{}, instruction}
    end
  end

  defmodule ValidatedCounter do
    use Jido.Agent, name: "validated_counter", plugins: [CountValidator]

    routes do
      route "validation.chain" do
        flow do
          handoff "next", selector: SelectNext, params: input()
          output result("next")
        end

        state(:unchanged)
      end

      route "validation.set" do
        flow schema: Jido.Joi.object(%{count: Jido.Joi.integer()}) do
          step "count", [count <- input(:count)] do
            {:ok, %{count: count}}
          end

          output result("count")
        end

        state(:unchanged)
      end
    end
  end

  defmodule CallbackPlugin do
    use Jido.Plugin
    def state_spec(_), do: {:owned, Jido.Joi.integer() |> Jido.Joi.default(0)}
    def directives(_), do: [Effect]

    def child_spec(%Init{options: opts}) do
      case opts[:mode] do
        :temporary ->
          %{id: __MODULE__, start: {Task, :start_link, [fn -> :ok end]}, restart: :temporary}

        :invalid ->
          %{id: __MODULE__}

        :missing_start ->
          %{id: __MODULE__, start: {__MODULE__, :missing, []}}

        :raise ->
          raise "private child failure"

        :throw ->
          throw(:private_child_failure)

        _ ->
          %{id: __MODULE__, start: {Task, :start_link, [fn -> :ok end]}}
      end
    end

    def await_ready(_, opts), do: status(opts)
    def after_commit(_, _, opts), do: status(opts)
    def dispatch(_, _, _, opts), do: status(opts)

    def admit(_, _, opts) do
      case opts[:mode] do
        :error -> {:error, :denied}
        :invalid -> :invalid
        :raise -> raise "private callback failure"
        _ -> {:ok, :runtime_input}
      end
    end

    defp status(opts) do
      case opts[:mode] do
        :error -> {:error, :denied}
        :invalid -> :invalid
        :raise -> raise "private callback failure"
        _ -> :ok
      end
    end
  end

  defmodule FirstOutbound do
    use Jido.Plugin
    def state_spec(_), do: {:first, Jido.Joi.atom() |> Jido.Joi.default(:first)}

    def prepare_outbound(runtime, signal, context, opts) do
      send(self(), {:outbound, :first, runtime, context.plugin_state, opts[:marker]})
      {:ok, update_in(signal.data[:trace], &["first" | List.wrap(&1)])}
    end
  end

  defmodule SecondOutbound do
    use Jido.Plugin
    def state_spec(_), do: {:second, Jido.Joi.atom() |> Jido.Joi.default(:second)}

    def prepare_outbound(runtime, signal, context, opts) do
      send(self(), {:outbound, :second, runtime, context.plugin_state, opts[:marker]})

      case opts[:mode] do
        :error -> {:error, :blocked}
        :invalid -> :invalid
        :invalid_signal -> {:ok, %{signal | source: "not a URI reference"}}
        :raise -> raise "private outbound failure"
        _ -> {:ok, update_in(signal.data[:trace], &["second" | List.wrap(&1)])}
      end
    end
  end

  @tag obligation: [
         "jido.agent_server.plugin_runtime.I1",
         "jido.agent_server.plugin_runtime.I9"
       ]
  test "runtime selection distinguishes unowned, dispatch and reduced Directives" do
    assert {:ok, [rootless]} = Jido.Plugin.Normalizer.normalize_all([NoRuntime])
    assert Plugin.directive_owner([rootless], %Effect{}) == nil
    assert {:ok, [owner]} = Jido.Plugin.Normalizer.normalize_all([CallbackPlugin])
    assert Plugin.directive_owner([owner], %Effect{}) == owner
    assert Plugin.directive_owner([%{owner | agent_server: nil}], %Effect{}) == nil
    assert Plugin.directive_owner([put_in(owner.agent_server.dispatch?, false)], %Effect{}) == nil
    assert {:ok, [reducer]} = Jido.Plugin.Normalizer.normalize_all([Labels])
    assert Plugin.directive_owner([reducer], %Effect{}) == :reduced
  end

  @tag obligation: "jido.agent_server.plugin_runtime.I9"
  test "a reduced Directive completes before the next effect without a dispatch callback", %{jido: jido} do
    handler = {__MODULE__, make_ref()}
    event = [:jido, :agent_server, :effects, :stop]

    :ok =
      :telemetry.attach(handler, event, fn _, counts, meta, test -> send(test, {:effects, counts, meta}) end, self())

    on_exit(fn -> :telemetry.detach(handler) end)

    assert {:ok, server} = Jido.start_agent(jido, LabelAgent, id: "labels")
    assert :ok = AgentServer.await_ready(server)
    emit = Jido.Agent.Directive.emit(signal("labels.done", %{}), {:pid, target: self()})
    request = signal("labels.add", %{event: "added", directives: [%Effect{label: "urgent"}, emit]})

    assert {:ok, %TurnResult{status: :committed, turn_id: id}} = AgentServer.call(server, request)
    assert %{agent: %{state: %{labels: ["urgent"]}}} = AgentServer.snapshot(server)
    assert_receive {:effects, counts, %{turn_id: ^id, status: :ok}}, 1_000
    assert %{directive_completed: 2, directive_count: 2} = counts
    assert_receive {:signal, %{type: "labels.done"}}, 1_000
  end

  @tag :tmp_dir
  @tag obligation: "jido.agent_server.plugin_runtime.I14"
  test "before_commit can reject a durable Turn and retain the last approved checkpoint", context do
    %{jido: jido} = restart_jido!(context, {Jido.Persistence.File, path: context.tmp_dir})
    assert {:ok, server} = Jido.start_agent(jido, ValidatedCounter, id: "validator")
    assert :ok = AgentServer.await_ready(server)

    # Let the durable writes and commit hook use their own time budgets before checking their result.
    call_opts = [timeout: 20_000]

    assert {:ok, %TurnResult{status: :committed, durability: :durable, agent_revision: 1}} =
             AgentServer.call(server, signal("validation.set", %{count: 2}), call_opts)

    assert {:ok, %TurnResult{status: :failed, durability: :durable, error: :count_above_limit, turn_id: failed_id}} =
             AgentServer.call(server, signal("validation.set", %{count: 9}), call_opts)

    assert %{agent: %{state: %{count: 2}}, agent_revision: 1} = AgentServer.snapshot(server)

    assert {:ok, %{state: %{count: 2}}, _revision, 1, %{id: ^failed_id, status: :failed}} =
             Jido.Persistence.load_agent_with_server_turn(jido, ValidatedCounter, "validator", [])
  end

  @tag obligation: "jido.agent_server.plugin_runtime.I4"
  test "recovery reloads transient input and rejects a different version" do
    agent = ValidatedCounter.instantiate!(id: "reload")
    {:ok, specs} = Jido.Plugin.Normalizer.normalize_all(Jido.Agent.Plugin.declarations(agent))
    data = %{plugin_specs: specs, plugin_refs: %{}, persistence: true, state_version: 1}
    input = %Jido.Plugin.Input{runtime: make_ref(), revalidate: 2}
    inputs = Jido.Plugin.Input.checkpoint(%{CountValidator => input})
    assert is_nil(inputs[CountValidator].runtime)
    receipt = %{admitted_signal: signal("validation.set", %{count: 2}), plugin_inputs: inputs}
    assert {:ok, live} = Plugin.revalidate(agent, receipt, %{}, data)
    assert is_reference(live.plugin_inputs[CountValidator].runtime)
    refute input.runtime == live.plugin_inputs[CountValidator].runtime
    stale = put_in(receipt.plugin_inputs[CountValidator].revalidate, 1)
    assert {:error, :stale_plugin_input} = Plugin.revalidate(agent, stale, %{}, data)
  end

  @tag :tmp_dir
  @tag obligation: "jido.agent_server.plugin_runtime.I14"
  test "the Store can commit or reject a change with the terminal checkpoint", context do
    %{jido: jido} = restart_jido!(context, {CounterStore, path: context.tmp_dir})
    assert {:ok, server} = Jido.start_agent(jido, ValidatedCounter, id: "counter")
    assert :ok = AgentServer.await_ready(server)
    assert {:ok, %{status: :committed}} = AgentServer.call(server, signal("validation.set", %{count: 1}))

    assert {:ok, %{status: :failed, error: :stale_count, turn_id: id}} =
             AgentServer.call(server, signal("validation.set", %{count: 3}))

    assert %{agent: %{state: %{count: 1}}, agent_revision: 1} = AgentServer.snapshot(server)

    assert {:ok, %{state: %{count: 1}}, _, 1, %{id: ^id, status: :failed}} =
             Jido.Persistence.load_agent_with_server_turn(jido, ValidatedCounter, "counter", [])
  end

  @tag :tmp_dir
  @tag obligation: "jido.agent_server.plugin_runtime.I14"
  test "a rejected handoff leaves the original checkpoint and does not run its successor", context do
    %{jido: jido} = restart_jido!(context, {CounterStore, path: context.tmp_dir})
    assert {:ok, server} = Jido.start_agent(jido, ValidatedCounter, id: "handoff")
    assert :ok = AgentServer.await_ready(server)

    assert {:ok, %{status: :failed, error: :stale_count}} =
             AgentServer.call(server, signal("validation.chain", %{count: 3}))

    assert {:ok, %{state: %{count: 0}}, _, 0, %{status: :failed}} =
             Jido.Persistence.load_agent_with_server_turn(jido, ValidatedCounter, "handoff", [])
  end

  @tag :tmp_dir
  @tag obligation: "jido.agent_server.plugin_runtime.I14"
  test "a Store without transaction support cannot drop a requested change", context do
    %{jido: jido} = restart_jido!(context, {Jido.Persistence.File, path: context.tmp_dir})
    assert {:ok, server} = Jido.start_agent(jido, ValidatedCounter, id: "unsupported")
    assert :ok = AgentServer.await_ready(server)

    assert {:ok, %{status: :failed, error: :checkpoint_transaction_not_supported}} =
             AgentServer.call(server, signal("validation.set", %{count: 1}))

    assert %{agent_revision: 0} = AgentServer.snapshot(server)
  end

  @tag obligation: "jido.agent_server.plugin_runtime.I8"
  test "outbound callbacks run in reverse order with their own state, root, and options" do
    signal = Jido.Signal.new!("plugin.output", %{trace: []}, source: "/test")

    context =
      struct!(Context,
        phase: :signal,
        turn_id: "turn",
        agent_id: "agent",
        source_signal: signal,
        effective_signal: signal,
        target: self(),
        state_version: 3,
        plugin_state: nil
      )

    assert {:ok, specs} =
             Jido.Plugin.Normalizer.normalize_all([
               {FirstOutbound, marker: :first_option},
               {SecondOutbound, marker: :second_option}
             ])

    refs = %{FirstOutbound => :first_root, SecondOutbound => :second_root}
    state = %{first: :first_state, second: :second_state}

    assert {:ok, prepared} = Callbacks.prepare_outbound(signal, specs, refs, context, state)
    assert prepared.data.trace == ["first", "second"]

    assert_receive {:outbound, :second, :second_root, :second_state, :second_option}
    assert_receive {:outbound, :first, :first_root, :first_state, :first_option}

    assert {:ok, [rootless]} = Jido.Plugin.Normalizer.normalize_all([NoRuntime])
    assert Callbacks.prepare_outbound(signal, [rootless], %{}, context, %{}) == {:ok, signal}
  end

  @tag obligation: "jido.agent_server.plugin_runtime.I8"
  test "outbound preparation preserves explicit errors and rejects callback faults" do
    signal = Jido.Signal.new!("plugin.output", %{}, source: "/test")

    context =
      struct!(Context,
        phase: :signal,
        turn_id: "turn",
        agent_id: "agent",
        source_signal: signal,
        effective_signal: signal,
        target: self(),
        state_version: 1,
        plugin_state: nil
      )

    for {mode, expected} <- [error: :blocked, invalid: :plugin_invalid_callback_result] do
      assert {:ok, [spec]} =
               Jido.Plugin.Normalizer.normalize_all([{SecondOutbound, mode: mode}])

      assert {:error, error} = Callbacks.prepare_outbound(signal, [spec], %{}, context, %{})
      assert error == expected or error.details.code == expected

      if mode == :invalid,
        do: assert(error.details.result == :invalid)
    end

    assert {:ok, [spec]} =
             Jido.Plugin.Normalizer.normalize_all([{SecondOutbound, mode: :invalid_signal}])

    assert {:error, invalid_signal} =
             Callbacks.prepare_outbound(signal, [spec], %{}, context, %{})

    assert invalid_signal.details.plugin == SecondOutbound
    assert [_ | _] = invalid_signal.details.errors

    assert {:ok, [spec]} = Jido.Plugin.Normalizer.normalize_all([{SecondOutbound, mode: :raise}])
    assert {:error, raised} = Callbacks.prepare_outbound(signal, [spec], %{}, context, %{})
    assert raised.details.code == :plugin_callback_failed
    assert raised.details.callback == :prepare_outbound
  end

  @tag obligation: "jido.agent_server.plugin_runtime.I1"
  test "child specifications accept one permanent root and retain structured failures" do
    init = %Init{agent_server: self(), agent_id: "agent", module: CallbackPlugin}
    assert {:ok, [rootless]} = Jido.Plugin.Normalizer.normalize_all([NoRuntime])
    assert Callbacks.child_spec(init, rootless) == :none

    assert {:ok, [valid]} = Jido.Plugin.Normalizer.normalize_all([CallbackPlugin])
    assert {:ok, child_spec} = Callbacks.child_spec(init, valid)
    assert child_spec.id == CallbackPlugin
    assert Map.get(child_spec, :restart, :permanent) == :permanent

    for {mode, detail} <- [temporary: :restart, invalid: :child_spec, missing_start: :reason] do
      assert {:ok, [spec]} = Jido.Plugin.Normalizer.normalize_all([{CallbackPlugin, mode: mode}])
      assert {:error, error} = Callbacks.child_spec(init, spec)
      assert error.details.plugin == CallbackPlugin
      assert error.details.facet == CallbackPlugin
      assert Map.has_key?(error.details, detail)
    end

    for {mode, detail} <- [raise: :error, throw: :reason] do
      assert {:ok, [spec]} = Jido.Plugin.Normalizer.normalize_all([{CallbackPlugin, mode: mode}])
      assert {:error, error} = Callbacks.child_spec(init, spec)
      assert error.details.plugin == CallbackPlugin
      assert error.details.facet == CallbackPlugin
      assert Map.has_key?(error.details, detail)

      if mode == :throw,
        do: assert(error.details.kind == :throw)
    end
  end

  @tag obligation: [
         "jido.agent_server.plugin_runtime.I4",
         "jido.agent_server.plugin_runtime.I6",
         "jido.agent_server.plugin_runtime.I9"
       ]
  test "callback adapters preserve explicit errors and report invalid or raised results" do
    agent =
      Jido.Agent.define!(%{name: "plugin_callback_rules"})
      |> Jido.Agent.instantiate!(id: "plugin-callback-rules")

    signal = Jido.Signal.new!("plugin.callback", %{}, source: "/test")
    assert {:ok, command} = Jido.AgentServer.Command.new(agent, signal)

    commit = %Commit{
      plugin: CallbackPlugin,
      turn_id: "turn",
      agent_id: agent.id,
      agent_module: agent.module,
      plugin_state: nil,
      state_version: 1
    }

    directive_context =
      struct!(Context,
        phase: :directive,
        turn_id: "turn",
        agent_id: agent.id,
        source_signal: signal,
        effective_signal: signal,
        state_version: 1,
        plugin_state: nil
      )

    for mode <- [:invalid, :raise] do
      assert {:ok, [spec]} = Jido.Plugin.Normalizer.normalize_all([{CallbackPlugin, mode: mode}])

      assert {:error, admission} = Callbacks.admit(command, [spec], %{}, 0)
      assert admission.details.plugin == CallbackPlugin

      assert {:error, notification} = Callbacks.after_commit(spec, nil, commit)
      assert notification.details.plugin == CallbackPlugin

      assert {:error, dispatch} = Callbacks.dispatch(spec, nil, %Effect{}, directive_context)
      assert dispatch.details.plugin == CallbackPlugin

      assert {:error, readiness} = Callbacks.await_ready(spec, nil)
      assert readiness.details.plugin == CallbackPlugin

      expected =
        if mode == :invalid, do: :plugin_invalid_callback_result, else: :plugin_callback_failed

      for error <- [admission, notification, dispatch, readiness] do
        assert error.details.code == expected

        if mode == :invalid,
          do: assert(error.details.result == :invalid)
      end
    end

    assert {:ok, [spec]} = Jido.Plugin.Normalizer.normalize_all([{CallbackPlugin, mode: :error}])
    assert Callbacks.admit(command, [spec], %{}, 0) == {:error, :denied}
    assert Callbacks.after_commit(spec, nil, commit) == {:error, :denied}
    assert Callbacks.dispatch(spec, nil, %Effect{}, directive_context) == {:error, :denied}
    assert Callbacks.await_ready(spec, nil) == {:error, :denied}
  end
end
