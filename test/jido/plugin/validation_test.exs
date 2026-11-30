defmodule Jido.Plugin.ValidationTest do
  use Jido.Test.Case, async: true

  alias Jido.Plugin
  alias Jido.Plugin.{Context, Init}

  defmodule Effect do
    defstruct [:value]
    def validate(%__MODULE__{} = directive), do: {:ok, directive}
  end

  defmodule Empty do
    use Jido.Plugin
  end

  defmodule Empty.Agent do
    @behaviour Jido.Plugin
  end

  defmodule Configurable do
    use Jido.Plugin

    @impl true
    defdelegate state_spec(opts), to: Jido.Plugin.ValidationTest.Configurable.Agent

    @impl true
    defdelegate directives(opts), to: Jido.Plugin.ValidationTest.Configurable.Agent

    @impl true
    defdelegate reduce(reduction, opts), to: Jido.Plugin.ValidationTest.Configurable.Agent

    @impl true
    defdelegate dispatch(runtime, directive, context, opts),
      to: Jido.Plugin.ValidationTest.Configurable.Server

    @impl true
    defdelegate prepare_outbound(runtime, signal, context, opts),
      to: Jido.Plugin.ValidationTest.Configurable.Server
  end

  defmodule Configurable.Agent do
    @behaviour Jido.Plugin
    def state_spec(opts), do: Keyword.get(opts, :state, {:owned, Zoi.integer()})
    def directives(opts), do: Keyword.get(opts, :directives, [Effect])
    def reduce(_reduction, opts), do: Keyword.fetch!(opts, :result)
  end

  defmodule Configurable.Server do
    @behaviour Jido.Plugin
    def dispatch(_, _, _, _), do: :ok

    def prepare_outbound(_, signal, _, opts),
      do: Keyword.get(opts, :dispatch_result, {:ok, signal})
  end

  defmodule NoState do
    use Jido.Plugin

    @impl true
    defdelegate reduce(reduction, opts), to: Jido.Plugin.ValidationTest.NoState.Agent
  end

  defmodule NoState.Agent do
    @behaviour Jido.Plugin
    def reduce(reduction, _), do: {:ok, reduction.plugin_state}
  end

  defmodule ThrowingChild do
    use Jido.Plugin

    @impl true
    defdelegate child_spec(init), to: Jido.Plugin.ValidationTest.ThrowingChild.Server
  end

  defmodule ThrowingChild.Server do
    @behaviour Jido.Plugin
    def child_spec(_), do: throw(:bad_child_spec)
  end

  defmodule OptionValidator do
    use Jido.Plugin

    @impl true
    defdelegate state_spec(opts), to: Jido.Plugin.ValidationTest.OptionValidator.Agent

    @impl true
    defdelegate directives(opts), to: Jido.Plugin.ValidationTest.OptionValidator.Agent

    @impl true
    defdelegate validate_options(opts), to: Jido.Plugin.ValidationTest.OptionValidator.Server

    @impl true
    defdelegate admit(runtime, admission, opts),
      to: Jido.Plugin.ValidationTest.OptionValidator.Server
  end

  defmodule OptionValidator.Server do
    @behaviour Jido.Plugin

    def validate_options(opts) do
      send(self(), {:callback, :validate_options, opts})

      case Keyword.fetch!(opts, :validation_result) do
        :raise -> raise ArgumentError, "Invalid Plugin options"
        :throw -> throw(:invalid_plugin_options)
        :exit -> exit(:invalid_plugin_options)
        result -> result
      end
    end

    def admit(_runtime, _admission, _opts), do: {:ok, nil}
  end

  defmodule OptionValidator.Agent do
    @behaviour Jido.Plugin

    def state_spec(opts) do
      send(self(), {:callback, :state_spec, opts})
      :none
    end

    def directives(opts) do
      send(self(), {:callback, :directives, opts})
      []
    end
  end

  defmodule RuntimeDeliveryAdapter do
    @behaviour Jido.Plugin.Timer.DeliveryAdapter

    @impl true
    def reconcile(_context, _desired), do: :ok

    @impl true
    def schedule(_context, _delay_ms, _signal), do: :ok
  end

  defmodule FailingDirectives do
    use Jido.Plugin

    @impl true
    defdelegate directives(opts), to: Jido.Plugin.ValidationTest.FailingDirectives.Agent
  end

  defmodule FailingDirectives.Agent do
    @behaviour Jido.Plugin

    def directives(opts) do
      case Keyword.fetch!(opts, :failure) do
        :raise -> raise ArgumentError, "Invalid Directive setting"
        :throw -> throw(:invalid_directive_setting)
        :exit -> exit(:invalid_directive_setting)
        {:returned, error} -> {:error, error}
      end
    end
  end

  defmodule FailingStateSpec do
    use Jido.Plugin

    @impl true
    defdelegate state_spec(opts), to: Jido.Plugin.ValidationTest.FailingStateSpec.Agent
  end

  defmodule FailingStateSpec.Agent do
    @behaviour Jido.Plugin

    def state_spec(opts) do
      case Keyword.fetch!(opts, :failure) do
        :raise -> raise ArgumentError, "Invalid Plugin setting"
        :throw -> throw(:invalid_plugin_setting)
        :exit -> exit(:invalid_plugin_setting)
        :returned -> {:error, Jido.Error.validation_error("Invalid Plugin setting")}
      end
    end
  end

  test "state schema callback exceptions return structured errors before composition" do
    for failure <- [:raise, :throw, :exit] do
      assert {:error, error} =
               Jido.Agent.define(%{
                 name: "bad_plugin_state_schema",
                 schema: Zoi.object(%{}, unrecognized_keys: :preserve),
                 plugins: [
                   %{
                     id: FailingStateSpec.id(),
                     provider: FailingStateSpec,
                     vsn: FailingStateSpec.vsn(),
                     data: %{failure: failure}
                   }
                 ]
               })

      assert error.message == "Agent Plugin state_spec/1 failed"
      assert error.details.plugin == FailingStateSpec
    end
  end

  test "state schema callback error structs are not treated as schema values" do
    assert {:error, error} =
             Jido.Agent.define(%{
               name: "returned_plugin_state_error",
               schema: Zoi.object(%{}, unrecognized_keys: :preserve),
               plugins: [
                 %{
                   id: FailingStateSpec.id(),
                   provider: FailingStateSpec,
                   vsn: FailingStateSpec.vsn(),
                   data: %{failure: :returned}
                 }
               ]
             })

    assert error.message == "Invalid Plugin setting"
  end

  test "a Plugin can use error as its state key" do
    assert {:ok, definition} =
             Jido.Agent.define(%{
               name: "error_field_plugin",
               schema: Zoi.object(%{}, unrecognized_keys: :preserve),
               plugins: [
                 %{
                   id: Configurable.id(),
                   provider: Configurable,
                   vsn: Configurable.vsn(),
                   data: %{state: {:error, Zoi.integer() |> Zoi.default(7)}}
                 }
               ]
             })

    assert {:ok, agent} = Jido.Agent.instantiate(definition, id: Jido.Id.uuid7())
    assert agent.state.error == 7
  end

  test "invalid Plugin declarations fail with a specific contract error" do
    for {declaration, fragment} <- [
          {Empty, "must use Jido.Plugin"},
          {{Configurable, [:invalid]}, "options must be a keyword list"},
          {42, "Invalid Agent Plugin declaration"},
          {Jido.Test.MissingPlugin, "could not be loaded"},
          {{Configurable, state: :invalid}, "state_spec/1 returned an invalid value"},
          {{Configurable, state: {:owned, Zoi.any() |> Zoi.refine(fn _ -> :ok end)}}, "options must be static data"},
          {{Configurable, directives: :invalid}, "directives/1 must return a list"},
          {{Configurable, directives: [42]}, "Directive modules must be atoms"},
          {{Configurable, directives: [Effect, Effect]}, "Directive modules must be unique"},
          {{Configurable, directives: []}, "dispatch requires Agent-owned Directives"},
          {NoState, "reduce/2 requires state_spec/1"}
        ] do
      assert {:error, error} = Jido.Plugin.Normalizer.normalize_all([declaration])
      assert error.message =~ fragment
    end

    assert {:error, error} = Jido.Agent.Plugin.compose_schema(Zoi.integer(), [])
    assert error.message =~ "domain schema must be a field-based Zoi object"
  end

  test "state_spec requires a usable Zoi schema and a safe state key" do
    for {state_spec, message} <- [
          {{nil, Zoi.integer()}, "Plugin-owned Agent state key must not be nil"},
          {{:__struct__, Zoi.integer()}, "Plugin-owned Agent state key is reserved"},
          {{:owned, %URI{scheme: "https"}}, "Plugin-owned Agent state schema must be a Zoi schema"}
        ] do
      assert {:error, %{__exception__: true} = error} =
               Jido.Plugin.Normalizer.normalize_all([{Configurable, state: state_spec}])

      assert error.message == message
      assert error.details.plugin == Configurable
    end

    assert {:error, %{__exception__: true} = error} =
             Jido.Agent.define(%{
               name: "invalid_plugin_schema",
               schema: Zoi.object(%{}, unrecognized_keys: :preserve),
               plugins: [
                 %{
                   id: Configurable.id(),
                   provider: Configurable,
                   vsn: Configurable.vsn(),
                   data: %{state: {:owned, %URI{scheme: "https"}}}
                 }
               ]
             })

    assert error.message == "Plugin-owned Agent state schema must be a Zoi schema"
  end

  test "normalizes options and declaration callbacks once for reusable specs" do
    original_opts = [validation_result: :ok]

    assert {:ok, [spec]} =
             Jido.Plugin.Normalizer.normalize_all([{OptionValidator, original_opts}])

    assert spec.options == original_opts
    assert_received {:callback, :validate_options, ^original_opts}
    assert_received {:callback, :state_spec, ^original_opts}
    assert_received {:callback, :directives, ^original_opts}
    refute_received {:callback, _, _}

    assert {:ok, [^spec]} = Jido.Plugin.Normalizer.normalize_all([spec])
    refute_received {:callback, _, _}

    init = %Init{agent_server: self(), agent_id: "agent", module: OptionValidator}

    assert {:ok, _schema} = Jido.Agent.Plugin.compose_schema(Zoi.object(%{}, unrecognized_keys: :preserve), [spec])

    assert {:ok, [{OptionValidator, ^original_opts}]} =
             Jido.Plugin.Normalizer.canonical_declarations([spec])

    assert :none = Jido.AgentServer.Plugin.Callbacks.child_spec(init, spec)
    refute_received {:callback, _, _}
  end

  test "runtime options change only mapped AgentServer facet options" do
    declaration = {Jido.Plugin.Timer, [retry_delay_ms: 10]}

    assert {:ok, [spec]} =
             Jido.Plugin.Normalizer.normalize_runtime(
               [declaration],
               [
                 {Empty, [ignored: true]},
                 {Jido.Plugin.Timer, [delivery_adapter: RuntimeDeliveryAdapter]}
               ]
             )

    assert spec.options == [retry_delay_ms: 10]
    assert spec.agent.options == []

    assert spec.agent_server.options == [
             retry_delay_ms: 10,
             delivery_adapter: RuntimeDeliveryAdapter
           ]

    assert {:error, error} =
             Jido.Plugin.Normalizer.normalize_runtime(
               [{Jido.Plugin.Audit, [max_entries: 5]}],
               [{Jido.Plugin.Audit, [max_entries: 10]}]
             )

    assert error.message ==
             "Plugin runtime options can contain only AgentServer-owned options"

    assert error.details.invalid_keys == [:max_entries]

    for runtime_options <- [
          :invalid,
          [{OptionValidator, :invalid}],
          [{OptionValidator, []}, {OptionValidator, []}],
          [{OptionValidator, [marker: :first, marker: :second]}]
        ] do
      assert {:error, %{__exception__: true}} =
               Jido.Plugin.Normalizer.normalize_runtime([declaration], runtime_options)
    end
  end

  test "direct preparation validates Plugin declarations once" do
    agent =
      Jido.Agent.define!(%{name: "prepared"})
      |> Jido.Agent.instantiate!(id: Jido.Id.uuid7())

    opts = [validation_result: :ok]

    agent = %{
      agent
      | plugins: [
          %{
            id: OptionValidator.id(),
            provider: OptionValidator,
            vsn: OptionValidator.vsn(),
            data: Map.new(opts)
          }
        ]
    }

    signal = Jido.Signal.new!("unrouted", %{}, source: "/test")

    assert {:error, %Jido.Error.ValidationError{code: :unmatched_input}} =
             Jido.Agent.Runner.prepare(agent, signal, [])

    assert_received {:callback, :validate_options, ^opts}
    assert_received {:callback, :state_spec, ^opts}
    assert_received {:callback, :directives, ^opts}
    refute_received {:callback, _, _}
  end

  test "a complete direct Turn reads Plugin declarations once" do
    agent =
      Jido.Agent.define!(%{
        name: "prepared_turn",
        routes: [
          %{
            path: "observe",
            handler: %{kind: :action, target: Jido.Test.AgentServer.Fixtures.ObserveExecutionBoundary},
            state: %{source: :output, path: []}
          }
        ]
      })
      |> Jido.Agent.instantiate!(id: Jido.Id.uuid7())

    opts = [validation_result: :ok]

    agent = %{
      agent
      | plugins: [
          %{
            id: OptionValidator.id(),
            provider: OptionValidator,
            vsn: OptionValidator.vsn(),
            data: Map.new(opts)
          }
        ]
    }

    signal = Jido.Signal.new!("observe", %{test_pid: self()}, source: "/test")

    assert {:ok, ^agent, []} = Jido.Agent.cmd(agent, signal)
    assert_received {:callback, :validate_options, ^opts}
    assert_received {:callback, :state_spec, ^opts}
    assert_received {:callback, :directives, ^opts}
    refute_received {:callback, _, _}

    assert {:ok, specs} = Jido.Plugin.Normalizer.normalize_all(Jido.Agent.Plugin.declarations(agent))
    assert_received {:callback, :validate_options, ^opts}
    assert_received {:callback, :state_spec, ^opts}
    assert_received {:callback, :directives, ^opts}
    command = %Jido.AgentServer.Command{agent: agent, signal: signal}

    assert {:ok, prepared} = Jido.Agent.Runner.prepare_admitted(command, signal, [], specs)
    assert {:ok, ^agent, []} = Jido.Agent.Runner.finish_for_server(prepared, {:ok, agent.state})
    refute_received {:callback, _, _}
  end

  test "false cannot be a Directive module" do
    assert {:error, %{__exception__: true}} =
             Jido.Plugin.Normalizer.normalize_all([{Configurable, directives: [false]}])
  end

  test "false cannot be a Plugin option owner" do
    manifest = %Jido.Plugin.Manifest{
      module: Configurable,
      agent: Configurable,
      option_keys: %{false => []}
    }

    assert {:error, %Jido.Error.ValidationError{message: message}} =
             Jido.Plugin.Manifest.validate(manifest, [])

    assert message == "Plugin option mapping has an unknown owner"
  end

  test "rejects mixed declarations and normalized specs before callbacks run" do
    original_opts = [validation_result: :ok]
    declaration = {OptionValidator, original_opts}

    assert {:ok, [spec]} = Jido.Plugin.Normalizer.normalize_all([declaration])
    assert_received {:callback, :validate_options, ^original_opts}
    assert_received {:callback, :state_spec, ^original_opts}
    assert_received {:callback, :directives, ^original_opts}
    refute_received {:callback, _, _}

    assert {:error, first_error} = Jido.Plugin.Normalizer.normalize_all([declaration, spec])
    assert {:error, second_error} = Jido.Plugin.Normalizer.normalize_all([spec, declaration])

    assert first_error.message ==
             "Agent Plugin declarations cannot mix normalized specs and declarations"

    assert first_error.details == %{normalized_specs: [spec], declarations: [declaration]}
    assert second_error.message == first_error.message
    assert second_error.details == first_error.details
    assert second_error.kind == first_error.kind
    assert second_error.class == first_error.class
    refute_received {:callback, _, _}
  end

  test "option validation preserves errors and rejects invalid callback results" do
    expected = Jido.Error.validation_error("Invalid Plugin options")

    assert {:error, ^expected} =
             Jido.Plugin.Normalizer.normalize_all([
               {OptionValidator, validation_result: {:error, expected}}
             ])

    assert {:error, error} =
             Jido.Plugin.Normalizer.normalize_all([
               {OptionValidator, validation_result: :invalid}
             ])

    assert error.message == "Agent Server Plugin validate_options/1 returned an invalid result"
    assert error.details.plugin == OptionValidator

    for invalid_options <- [[:not_keyword], :not_a_list] do
      assert {:error, error} =
               Jido.Plugin.Normalizer.normalize_all([
                 {OptionValidator, validation_result: {:ok, invalid_options}}
               ])

      assert error.message == "Agent Server Plugin validate_options/1 returned an invalid result"
      assert error.details.plugin == OptionValidator
      assert error.details.result == {:ok, invalid_options}
    end

    assert {:error, :invalid_plugin_options} =
             Jido.Plugin.Normalizer.normalize_all([
               {OptionValidator, validation_result: {:error, :invalid_plugin_options}}
             ])
  end

  test "option validation exceptions become Plugin-scoped structured errors" do
    for {failure, kind} <- [raise: :error, throw: :throw, exit: :exit] do
      assert {:error, %Jido.Error.ExecutionError{} = error} =
               Jido.Plugin.Normalizer.normalize_all([
                 {OptionValidator, validation_result: failure}
               ])

      assert error.message == "Agent Server Plugin option validation failed"
      assert error.details.plugin == OptionValidator

      if kind == :error do
        assert %ArgumentError{message: "Invalid Plugin options"} = error.details.error
      else
        assert error.details.kind == kind
        assert error.details.reason == :invalid_plugin_options
      end
    end
  end

  test "directives callback failures keep their original structured error" do
    for {failure, kind} <- [raise: :error, throw: :throw, exit: :exit] do
      assert {:error, %Jido.Error.ExecutionError{} = error} =
               Jido.Plugin.Normalizer.normalize_all([{FailingDirectives, failure: failure}])

      assert error.message == "Agent Plugin directives/1 failed"
      assert error.details.plugin == FailingDirectives

      if kind == :error do
        assert %ArgumentError{message: "Invalid Directive setting"} = error.details.error
      else
        assert error.details.kind == kind
        assert error.details.reason == :invalid_directive_setting
      end
    end

    expected = Jido.Error.validation_error("Invalid Directive setting")

    assert {:error, ^expected} =
             Jido.Plugin.Normalizer.normalize_all([
               {FailingDirectives, failure: {:returned, expected}}
             ])

    assert {:error, :invalid_directive_setting} =
             Jido.Plugin.Normalizer.normalize_all([
               {FailingDirectives, failure: {:returned, :invalid_directive_setting}}
             ])
  end

  test "Directive owners must be loaded struct modules" do
    for {directive, message} <- [
          {Jido.Test.MissingDirective, "must be loaded"},
          {String, "must define a struct"}
        ] do
      assert {:error, error} =
               Jido.Plugin.Normalizer.normalize_all([{Configurable, directives: [directive]}])

      assert error.message == "Agent Plugin Directive modules #{message}"
      assert error.details.plugin == Configurable
      assert error.details.directive == directive
    end
  end

  test "invalid Plugin state and callback results do not return a candidate state" do
    agent =
      Jido.Agent.define!(%{
        name: "plugin_pipeline_validation",
        schema: Zoi.object(%{owned: Zoi.integer()}, unrecognized_keys: :preserve)
      })
      |> Jido.Agent.instantiate!(id: Jido.Id.uuid7(), state: %{owned: 1})

    source = signal("plugin.pipeline")

    for {result, message} <- [
          {{:ok, "invalid"}, "Plugin-owned Agent state field is invalid"},
          {:invalid, "Agent Plugin reduce/2 returned an invalid result"}
        ] do
      {:ok, specs} = Jido.Plugin.Normalizer.normalize_all([{Configurable, result: result}])

      assert {:error, error} =
               Jido.Agent.Plugin.Pipeline.run(
                 {:ok, %{owned: 1}, [%Effect{value: 2}]},
                 agent,
                 source,
                 %{},
                 Jido.Agent.Plugin.specs(specs)
               )

      assert error.message == message
    end

    {:ok, specs} = Jido.Plugin.Normalizer.normalize_all([{Configurable, result: {:ok, 2}}])

    assert {:ok, %{owned: 2}, []} =
             Jido.Agent.Plugin.Pipeline.run(
               {:ok, %{owned: 1}, []},
               agent,
               source,
               %{},
               Jido.Agent.Plugin.specs(specs)
             )

    assert Plugin.directive_owner(specs, :unknown) == nil

    assert {:ok, %Effect{}} = Jido.Agent.Directive.validate(%Effect{})
  end

  test "outbound preparation rejects invalid results and preserves explicit errors" do
    outbound = signal("plugin.output")

    context = %Context{
      phase: :signal,
      turn_id: "turn",
      agent_id: "agent",
      source_signal: outbound,
      effective_signal: outbound,
      target: {:noop, []},
      state_version: 1,
      plugin_state: nil
    }

    for result <- [{:error, :blocked}, :invalid] do
      {:ok, specs} =
        Jido.Plugin.Normalizer.normalize_all([{Configurable, dispatch_result: result}])

      assert {:error, error} =
               Jido.AgentServer.Plugin.Callbacks.prepare_outbound(
                 outbound,
                 specs,
                 %{},
                 context,
                 %{owned: 1}
               )

      if result == :invalid,
        do: assert(error.message == "Agent Server Plugin prepare_outbound/4 returned an invalid result"),
        else: assert(error == :blocked)
    end
  end

  test "outbound preparation validates the complete Signal after a transform" do
    outbound = signal("plugin.output")
    invalid = %{outbound | source: "not a URI reference"}

    context = %Context{
      phase: :signal,
      turn_id: "turn",
      agent_id: "agent",
      source_signal: outbound,
      effective_signal: outbound,
      target: {:noop, []},
      state_version: 1,
      plugin_state: nil
    }

    {:ok, specs} =
      Jido.Plugin.Normalizer.normalize_all([{Configurable, dispatch_result: {:ok, invalid}}])

    assert {:error, %Jido.Error.ExecutionError{} = error} =
             Jido.AgentServer.Plugin.Callbacks.prepare_outbound(outbound, specs, %{}, context, %{
               owned: 1
             })

    assert error.message == "Agent Server Plugin prepare_outbound/4 returned an invalid Signal"
    assert error.details.plugin == Configurable
    assert [_error | _rest] = error.details.errors
  end

  test "child spec throws and unavailable owners return errors" do
    pid = spawn(fn -> :ok end)
    ref = Process.monitor(pid)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}
    init = %Init{agent_server: pid, agent_id: "agent", module: ThrowingChild}
    assert {:error, {:agent_server_unavailable, _}} = Jido.AgentServer.Plugin.state(init)
    assert {:ok, [spec]} = Jido.Plugin.Normalizer.normalize_all([ThrowingChild])
    assert {:error, error} = Jido.AgentServer.Plugin.Callbacks.child_spec(init, spec)
    assert error.message == "Agent Server Plugin child_spec/1 failed"
    assert error.details.kind == :throw
    assert error.details.reason == :bad_child_spec
  end
end
