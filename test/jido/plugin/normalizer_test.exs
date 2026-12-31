defmodule Jido.Plugin.NormalizerTest do
  use Covenant.Case, component: "jido.plugin", async: true

  alias Jido.Plugin
  alias Jido.Plugin.Normalizer

  defmodule Effect do
    use Jido.Agent.Directive
    defstruct [:value]

    @impl true
    def validate(%__MODULE__{} = directive), do: {:ok, directive}
  end

  defmodule PlainStruct do
    defstruct [:value]
  end

  defmodule ValidatorWithoutStruct do
    def validate(value), do: {:ok, value}
  end

  defmodule Configurable do
    use Jido.Plugin,
      id: "contract.configurable",
      vsn: 4,
      option_keys: [
        agent: [:state_spec, :directives],
        agent_server: [:validation]
      ]

    @impl true
    def state_spec(opts) do
      send(self(), {:callback, :state_spec, opts})
      Keyword.get(opts, :state_spec, {:owned, Jido.Joi.integer() |> Jido.Joi.default(0)})
    end

    @impl true
    def directives(opts) do
      send(self(), {:callback, :directives, opts})

      case Keyword.get(opts, :directives, [Effect]) do
        :improper -> [Effect | :invalid_tail]
        result -> result
      end
    end

    @impl true
    def reduce(reduction, _opts), do: {:ok, reduction.plugin_state}

    @impl true
    def validate_options(opts) do
      send(self(), {:callback, :validate_options, opts})

      case Keyword.get(opts, :validation, :ok) do
        :raise -> raise ArgumentError, "bad Plugin options"
        :throw -> throw(:bad_plugin_options)
        :exit -> exit(:bad_plugin_options)
        result -> result
      end
    end

    @impl true
    def admit(_runtime, _admission, _opts), do: {:ok, nil}
  end

  defmodule OtherOwner do
    use Jido.Plugin
    def state_spec(_opts), do: {:other, Jido.Joi.integer() |> Jido.Joi.default(0)}
    def directives(_opts), do: [Effect]
    def reduce(reduction, _opts), do: {:ok, reduction.plugin_state}
  end

  defmodule SameStateOwner do
    use Jido.Plugin
    def state_spec(_opts), do: {:owned, Jido.Joi.integer() |> Jido.Joi.default(0)}
  end

  defmodule DistinctStateOwner do
    use Jido.Plugin
    def state_spec(_opts), do: {:distinct, Jido.Joi.integer() |> Jido.Joi.default(0)}
  end

  defmodule Full do
    use Jido.Plugin,
      vsn: 3,
      option_keys: [
        agent: [:agent_option],
        agent_server: [:server_option],
        persistence: [:persistence_option]
      ]

    def prepare(_preparation, opts), do: {:ok, opts}
    def state_spec(_opts), do: {:full_owned, Jido.Joi.integer() |> Jido.Joi.default(0)}
    def directives(_opts), do: [Effect]
    def reduce(reduction, _opts), do: {:ok, reduction.plugin_state}
    def validate_options(_opts), do: :ok
    def admit(_runtime, _admission, opts), do: {:ok, opts}
    def prepare_outbound(_runtime, signal, _context, _opts), do: {:ok, signal}
    def dispatch(_runtime, _directive, _context, _opts), do: :ok
    def child_spec(_init), do: %{id: __MODULE__, start: {Task, :start_link, [fn -> :ok end]}}
    def await_ready(_runtime, _opts), do: :ok
    def after_commit(_runtime, _commit, _opts), do: :ok
    def dump(value, _context, _opts), do: {:ok, value}
    def load(value, _context, _opts), do: {:ok, value}
  end

  defmodule DumpOnly do
    use Jido.Plugin
    def state_spec(_opts), do: {:dumped, Jido.Joi.integer()}
    def dump(value, _context, _opts), do: {:ok, value}
  end

  defmodule LoadOnly do
    use Jido.Plugin
    def state_spec(_opts), do: {:loaded, Jido.Joi.integer()}
    def load(value, _context, _opts), do: {:ok, value}
  end

  defmodule UnownedDispatch do
    use Jido.Plugin
    def dispatch(_runtime, _directive, _context, _opts), do: :ok
  end

  defmodule UnhandledDirective do
    use Jido.Plugin
    def directives(_opts), do: [Effect]
  end

  defmodule LegacyDirectiveValidation do
    use Jido.Plugin
    def state_spec(_opts), do: {:legacy_directive, Jido.Joi.integer()}
    def directives(_opts), do: [Effect]
    def reduce(reduction, _opts), do: {:ok, reduction.plugin_state}
    def validate_directive(directive, _opts), do: {:ok, directive}
  end

  defmodule LegacyStateUpdate do
    use Jido.Plugin
    def state_spec(_opts), do: {:legacy_state, Jido.Joi.integer()}
    def reduce(reduction, _opts), do: {:ok, reduction.plugin_state}
    def update_state(state, _directive, _opts), do: {:ok, state}
  end

  defmodule DynamicSchema do
    use Jido.Plugin
    def state_spec(_opts), do: {:dynamic, Jido.Joi.any() |> Jido.Joi.default(self())}
  end

  defmodule StateResult do
    use Jido.Plugin
    def state_spec(opts), do: Keyword.fetch!(opts, :result)
  end

  defmodule ServerOnly do
    use Jido.Plugin
    def admit(_runtime, _admission, _opts), do: {:ok, nil}
  end

  defmodule ReadinessOnly do
    use Jido.Plugin
    def await_ready(_runtime, _opts), do: {:error, :still_starting}
  end

  @tag obligation: ["jido.plugin.I1", "jido.plugin.I2"]
  test "one declaration exposes stable identity and exact callback owners" do
    assert Configurable.id() == "contract.configurable"
    assert Configurable.vsn() == 4
    assert {:ok, [%{manifest: manifest}]} = Normalizer.normalize_all([Configurable])
    assert manifest.module == Configurable
    assert manifest.vsn == 4
    assert manifest.agent == Configurable
    assert manifest.agent_server == Configurable
    assert manifest.persistence == nil

    assert Plugin.owner_callbacks() == [
             agent: [
               prepare: 2,
               prepare_route_input: 4,
               select_route: 2,
               state_spec: 1,
               init_state: 1,
               directives: 1,
               reduce: 2
             ],
             agent_server: [
               validate_options: 1,
               admit: 3,
               prepare_outbound: 4,
               dispatch: 4,
               child_spec: 1,
               await_ready: 2,
               before_commit: 3,
               after_commit: 3
             ],
             persistence: [dump: 3, load: 3]
           ]
  end

  @tag obligation: "jido.plugin.I4"
  test "declarations normalize once and retain order and exact options" do
    options = [state_spec: {:owned, Jido.Joi.integer()}, directives: [], validation: :ok]
    declaration = {Configurable, options}

    assert {:ok, [spec]} = Normalizer.normalize_all([declaration])
    assert spec.module == Configurable
    assert spec.options == options
    assert spec.agent.options == Keyword.take(options, [:state_spec, :directives])
    assert spec.agent_server.options == [validation: :ok]

    assert_received {:callback, :state_spec, agent_options}
    assert agent_options == spec.agent.options
    assert_received {:callback, :directives, ^agent_options}
    assert_received {:callback, :validate_options, [validation: :ok]}
    refute_received {:callback, _, _}

    assert {:ok, [^spec]} = Normalizer.normalize_all([spec])
    assert {:ok, [{Configurable, ^options}]} = Normalizer.canonical_declarations([spec])
    assert {:ok, [{Configurable, ^options}]} = Normalizer.declarations([spec])
    refute_received {:callback, _, _}

    assert {:ok, [first, second]} =
             Normalizer.normalize_all([
               declaration,
               {DistinctStateOwner, []}
             ])

    assert [first.module, second.module] == [Configurable, DistinctStateOwner]
  end

  @tag obligation: "jido.plugin.I4"
  test "reused Specs are checked without running declaration callbacks" do
    assert {:ok, [spec]} = Normalizer.normalize_all([{Configurable, validation: :ok}])
    assert_received {:callback, :state_spec, []}
    assert_received {:callback, :directives, []}
    assert_received {:callback, :validate_options, [validation: :ok]}

    invalid_specs = [
      %{spec | options: [:invalid]},
      %{spec | options: %{validation: :ok}},
      %{spec | manifest: %{spec.manifest | module: OtherOwner}},
      %{spec | agent: :invalid},
      %{spec | agent: nil},
      %{spec | agent: %{spec.agent | package: OtherOwner}},
      %{spec | agent: %{spec.agent | module: OtherOwner}},
      %{spec | agent: %{spec.agent | options: [state_spec: :none]}},
      %{spec | agent: %{spec.agent | state_key: nil}},
      %{spec | agent: %{spec.agent | state_schema: nil}},
      %{spec | agent: %{spec.agent | directive_modules: [String]}},
      %{spec | agent_server: :invalid},
      %{spec | agent_server: nil},
      %{spec | agent_server: %{spec.agent_server | package: OtherOwner}},
      %{spec | agent_server: %{spec.agent_server | module: OtherOwner}},
      %{spec | agent_server: %{spec.agent_server | options: []}},
      %{spec | agent_server: %{spec.agent_server | dispatch?: true}},
      %{spec | agent_server: %{spec.agent_server | runtime?: true}}
    ]

    for invalid <- invalid_specs do
      assert {:error, %Jido.Error.ValidationError{}} = Normalizer.normalize_all([invalid])
      assert {:error, %Jido.Error.ValidationError{}} = Normalizer.declarations([invalid])
    end

    refute_received {:callback, _, _}
  end

  @tag obligation: "jido.plugin.I4"
  test "invalid reused Specs identify the failed aggregate or owner" do
    assert {:ok, [spec]} = Normalizer.normalize_all([{Configurable, validation: :ok}])

    invalid_spec = %{spec | options: %{validation: :ok}}

    assert {:error,
            %Jido.Error.ValidationError{
              details: %{plugin: Configurable, spec: ^invalid_spec}
            }} = Normalizer.normalize_all([invalid_spec])

    invalid_owner = %{spec.agent | package: OtherOwner}
    invalid_spec = %{spec | agent: invalid_owner}

    assert {:error,
            %Jido.Error.ValidationError{
              details: %{
                plugin: Configurable,
                owner: :agent,
                spec: ^invalid_owner
              }
            }} = Normalizer.normalize_all([invalid_spec])
  end

  @tag obligation: ["jido.plugin.I4", "jido.plugin.I6"]
  test "reused complete Specs require exact owner values" do
    options = [agent_option: 1, server_option: 2, persistence_option: 3]
    assert {:ok, [spec]} = Normalizer.normalize_all([{Full, options}])
    assert {:ok, [^spec]} = Normalizer.normalize_all([spec])

    invalid_specs = [
      %{spec | options: Keyword.put(options, :agent_option, 1.0)},
      %{spec | agent: %{spec.agent | options: [agent_option: 1.0]}},
      %{spec | persistence: nil},
      %{spec | persistence: :invalid},
      %{spec | persistence: %{spec.persistence | package: OtherOwner}},
      %{spec | persistence: %{spec.persistence | module: OtherOwner}},
      %{spec | persistence: %{spec.persistence | options: [persistence_option: 3.0]}},
      %{spec | persistence: %{spec.persistence | vsn: 4}}
    ]

    for invalid <- invalid_specs do
      assert {:error, %Jido.Error.ValidationError{}} = Normalizer.normalize_all([invalid])
    end

    assert {:ok, [server_only]} = Normalizer.normalize_all([ServerOnly])
    assert {:ok, [^server_only]} = Normalizer.normalize_all([server_only])

    assert {:ok, [agent_only]} = Normalizer.normalize_all([DistinctStateOwner])
    assert {:ok, [^agent_only]} = Normalizer.normalize_all([agent_only])

    assert {:ok, [stateless_agent]} =
             Normalizer.normalize_all([{StateResult, result: :none}])

    assert {:ok, [^stateless_agent]} = Normalizer.normalize_all([stateless_agent])
  end

  @tag obligation: "jido.plugin.I4"
  test "reused Specs reject invalid module atoms before loading" do
    assert {:ok, [spec]} = Normalizer.normalize_all([{Configurable, validation: :ok}])

    for module <- [nil, true, false] do
      invalid = %{spec | module: module, manifest: %{spec.manifest | module: module}}

      assert {:error, %{details: %{plugin: ^module, reason: :invalid_module}}} =
               Normalizer.normalize_all([invalid])
    end
  end

  @tag obligation: "jido.plugin.I4"
  test "normalization rejects malformed, mixed, repeated, and unloaded declarations" do
    assert {:ok, [spec]} = Normalizer.normalize_all([{Configurable, validation: :ok}])

    assert {:error, %{details: %{plugins: :not_a_list}}} =
             Normalizer.normalize_all(:not_a_list)

    assert {:error, %{details: %{plugins: :not_a_list}}} =
             Normalizer.declarations(:not_a_list)

    assert {:error, %{details: %{plugin: 42}}} = Normalizer.normalize_all([42])

    for declaration <- [nil, true, false, {nil, []}, {true, []}, {false, []}] do
      assert {:error, %{details: %{plugin: ^declaration}}} =
               Normalizer.normalize_all([declaration])

      assert {:error, %{details: %{plugin: ^declaration}}} =
               Normalizer.declarations([declaration])
    end

    assert {:error, %{details: %{plugin: Configurable, options: [:invalid]}}} =
             Normalizer.normalize_all([{Configurable, [:invalid]}])

    assert {:error, %{details: %{plugin: Jido.Test.MissingGenericPlugin, reason: :nofile}}} =
             Normalizer.normalize_all([Jido.Test.MissingGenericPlugin])

    assert {:error, %{details: %{plugin: Configurable, declarations: [_, _]}}} =
             Normalizer.normalize_all([Configurable, Configurable])

    assert {:error, %{details: %{normalized_specs: [^spec], declarations: [Configurable]}}} =
             Normalizer.normalize_all([spec, Configurable])

    assert {:error, %{details: %{normalized_specs: [^spec], declarations: [Configurable]}}} =
             Normalizer.declarations([spec, Configurable])

    assert {:ok, [{Configurable, [validation: :ok]}]} = Normalizer.declarations([spec])

    assert {:ok, [{Configurable, []}]} = Normalizer.declarations([Configurable])

    assert {:error, %{details: %{plugin: {"not-a-module", []}}}} =
             Normalizer.normalize_all([{"not-a-module", []}])

    assert {:error, %{message: "Plugin declaration options must be unique"}} =
             Normalizer.normalize_all([{Configurable, validation: :ok, validation: :ok}])
  end

  @tag obligation: ["jido.plugin.I2", "jido.plugin.I6"]
  test "a complete declaration produces narrow owner Specs" do
    options = [agent_option: :agent, server_option: :server, persistence_option: :store]
    assert {:ok, [spec]} = Normalizer.normalize_all([{Full, options}])

    assert spec.manifest.vsn == 3
    assert spec.agent.package == Full
    assert spec.agent.module == Full
    assert spec.agent.options == [agent_option: :agent]
    assert spec.agent.state_key == :full_owned
    assert Jido.Joi.Schema.kind(spec.agent.state_schema) == :integer
    assert spec.agent.directive_modules == [Effect]

    assert spec.agent_server.package == Full
    assert spec.agent_server.module == Full
    assert spec.agent_server.options == [server_option: :server]
    assert spec.agent_server.dispatch?
    assert spec.agent_server.runtime?

    assert spec.persistence.package == Full
    assert spec.persistence.module == Full
    assert spec.persistence.options == [persistence_option: :store]
    assert spec.persistence.vsn == 3
  end

  @tag obligation: ["jido.plugin.I5", "jido.plugin.I6"]
  test "paired callbacks and owned values are required" do
    for package <- [DumpOnly, LoadOnly] do
      assert {:error, %{details: %{plugin: ^package}}} =
               Normalizer.normalize_all([package])
    end

    assert {:error, %{details: %{plugin: UnownedDispatch}}} =
             Normalizer.normalize_all([UnownedDispatch])

    assert {:error, %{details: %{plugin: UnhandledDirective}}} =
             Normalizer.normalize_all([UnhandledDirective])
  end

  @tag obligation: "jido.plugin.I6"
  test "readiness requires a runtime root on both declaration paths" do
    spec = %Plugin.Spec{
      module: ReadinessOnly,
      options: [],
      manifest: ReadinessOnly.__jido_plugin__(),
      agent_server: %Plugin.Spec.Runtime{module: ReadinessOnly, package: ReadinessOnly, options: []}
    }

    for result <- [
          Normalizer.normalize_all([ReadinessOnly]),
          Normalizer.normalize_all([spec]),
          define_with_plugin(ReadinessOnly, %{})
        ] do
      assert {:error,
              %Jido.Error.ValidationError{
                details: %{plugin: ReadinessOnly, callback: {:await_ready, 2}, requires: {:child_spec, 1}}
              }} = result
    end

    assert {:ok, [%{agent_server: %{runtime?: false}}]} = Normalizer.normalize_all([ServerOnly])
    assert {:ok, [%{agent_server: %{runtime?: true}}]} = Normalizer.normalize_all([Full])
  end

  @tag obligation: "jido.plugin.I5"
  test "removed callback forms and dynamic state schemas are rejected" do
    assert {:error, %{details: %{plugin: LegacyDirectiveValidation, callback: {:validate_directive, 2}}}} =
             Normalizer.normalize_all([LegacyDirectiveValidation])

    assert {:error, %{details: %{plugin: LegacyStateUpdate, callback: {:update_state, 3}}}} =
             Normalizer.normalize_all([LegacyStateUpdate])

    assert {:error, %{details: %{plugin: DynamicSchema, state_key: :dynamic, reason: _reason}}} =
             Normalizer.normalize_all([DynamicSchema])
  end

  @tag obligation: "jido.plugin.I5"
  test "Agent callback declarations require safe state and Directive ownership" do
    for {state_spec, detail} <- [
          {{nil, Jido.Joi.integer()}, {:state_key, nil}},
          {{:__struct__, Jido.Joi.integer()}, {:state_key, :__struct__}},
          {{"owned", Jido.Joi.integer()}, {:value, {"owned", Jido.Joi.integer()}}},
          {{:owned, %URI{}}, {:schema, %URI{}}},
          {:invalid, {:value, :invalid}}
        ] do
      assert {:error, %{details: details}} =
               Normalizer.normalize_all([
                 {Configurable, state_spec: state_spec, validation: :ok}
               ])

      assert details.plugin == Configurable
      assert Map.fetch!(details, elem(detail, 0)) == elem(detail, 1)
    end

    for {directives, detail} <- [
          {:invalid, {:directives, :invalid}},
          {[42], {:directives, [42]}},
          {[Effect, Effect], {:directives, [Effect, Effect]}},
          {[Jido.Test.MissingGenericDirective], {:directive, Jido.Test.MissingGenericDirective}},
          {[String], {:directive, String}},
          {[ValidatorWithoutStruct], {:directive, ValidatorWithoutStruct}},
          {[PlainStruct], {:directive, PlainStruct}}
        ] do
      assert {:error, %{details: details}} =
               Normalizer.normalize_all([
                 {Configurable, directives: directives, validation: :ok}
               ])

      assert details.plugin == Configurable
      assert Map.fetch!(details, elem(detail, 0)) == elem(detail, 1)
    end

    assert {:error, %{details: %{plugin: Configurable}}} =
             Normalizer.normalize_all([
               {Configurable, directives: [Jido.Agent.Directive.Emit], validation: :ok}
             ])

    assert {:error, %{details: %{state_key: :owned}}} =
             Normalizer.normalize_all([
               {Configurable, validation: :ok},
               SameStateOwner
             ])

    assert {:error, %{details: %{directive: Effect}}} =
             Normalizer.normalize_all([
               {Configurable, validation: :ok},
               OtherOwner
             ])
  end

  @tag obligation: "jido.plugin.I5"
  test "Directive ownership rejects nil" do
    assert {:ok, [spec]} = Normalizer.normalize_all([Configurable])
    invalid_spec = %{spec | agent: %{spec.agent | directive_modules: [nil]}}

    for result <- [
          Normalizer.normalize_all([{Configurable, directives: [nil]}]),
          Normalizer.normalize_all([invalid_spec]),
          define_with_plugin(Configurable, %{directives: [nil]})
        ] do
      assert {:error, %Jido.Error.ValidationError{details: %{plugin: Configurable, directive: nil}}} = result
    end
  end

  @tag obligation: ["jido.plugin.I5", "jido.plugin.I7"]
  test "Directive ownership rejects improper lists" do
    assert {:ok, [spec]} = Normalizer.normalize_all([Configurable])
    improper = [Effect | :invalid_tail]
    invalid_spec = %{spec | agent: %{spec.agent | directive_modules: improper}}

    for result <- [
          Normalizer.normalize_all([{Configurable, directives: :improper}]),
          Normalizer.normalize_all([invalid_spec]),
          define_with_plugin(Configurable, %{directives: :improper})
        ] do
      assert {:error, %Jido.Error.ValidationError{details: %{plugin: Configurable, directives: ^improper}}} = result
    end
  end

  @tag obligation: ["jido.plugin.I6", "jido.plugin.I7"]
  test "option validation preserves explicit errors and contains faults" do
    expected = Jido.Error.validation_error("rejected")

    assert {:error, ^expected} =
             Normalizer.normalize_all([{Configurable, validation: {:error, expected}}])

    assert {:error, :rejected} =
             Normalizer.normalize_all([{Configurable, validation: {:error, :rejected}}])

    assert {:error, invalid} =
             Normalizer.normalize_all([{Configurable, validation: :invalid}])

    assert invalid.details.code == :plugin_invalid_callback_result
    assert invalid.details.plugin == Configurable
    assert invalid.details.result == :invalid

    for failure <- [:raise, :throw, :exit] do
      assert {:error, fault} =
               Normalizer.normalize_all([{Configurable, validation: failure}])

      assert fault.details.code == :plugin_callback_failed
      assert fault.details.plugin == Configurable
      assert fault.details.callback == :validate_options

      case failure do
        :raise -> assert %ArgumentError{} = fault.details.error
        kind -> assert %{kind: ^kind, reason: :bad_plugin_options} = fault.details
      end
    end
  end

  @tag obligation: "jido.plugin.I7"
  test "state and Directive callbacks preserve explicit errors" do
    expected = Jido.Error.validation_error("state rejected")

    assert {:error, ^expected} =
             Normalizer.normalize_all([{StateResult, result: {:error, expected}}])

    assert {:ok, [error_key]} =
             Normalizer.normalize_all([{StateResult, result: {:error, Jido.Joi.integer()}}])

    assert error_key.agent.state_key == :error

    assert {:error, :directives_rejected} =
             Normalizer.normalize_all([
               {Configurable, directives: {:error, :directives_rejected}, validation: :ok}
             ])
  end

  @tag obligation: "jido.plugin.I7"
  test "state declaration preserves explicit reasons at Agent definition" do
    for reason <- [:rejected, %{code: :rejected}, %URI{}] do
      result = {:error, reason}
      assert Normalizer.normalize_all([{StateResult, result: result}]) === result
      assert define_with_plugin(StateResult, %{result: result}) === result
    end

    schema = Jido.Joi.integer() |> Jido.Joi.default(0)
    assert {:ok, definition} = define_with_plugin(StateResult, %{result: {:error, schema}})
    assert {:ok, %{state: %{error: 0}}} = Jido.Agent.instantiate(definition, id: "state-owner")

    assert {:ok, [spec]} = Normalizer.normalize_all([{StateResult, result: {:error, schema}}])
    invalid = %{spec | agent: %{spec.agent | state_schema: :invalid}}
    assert {:error, %Jido.Error.ValidationError{}} = Normalizer.normalize_all([invalid])
  end

  @tag obligation: "jido.plugin.I5"
  test "Directive lookup returns only the Plugin that declared the type" do
    assert {:ok, [spec]} = Normalizer.normalize_all([{Configurable, validation: :ok}])
    assert {:ok, [server]} = Normalizer.normalize_all([ServerOnly])
    assert Plugin.directive_owner([spec], %Effect{}) == spec
    assert Plugin.directive_owner([server, spec], %Effect{}) == spec
    assert Plugin.directive_owner([spec], %PlainStruct{}) == nil
    assert Plugin.directive_owner(:invalid, %Effect{}) == nil
  end

  defp define_with_plugin(module, data) do
    Jido.Agent.define(%{
      name: "plugin_contract",
      plugins: [%{provider: module, id: module.id(), vsn: module.vsn(), data: data}]
    })
  end
end
