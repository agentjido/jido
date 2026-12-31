# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.PluginTest do
  use Plumbline.APICase, async: true

  public_api Jido.Plugin do
    @callback admit(nil | term(), Jido.Plugin.Context.Admission.t(), keyword()) ::
                {:error, term()} | {:ok, term()} | {:ok, term(), {:revalidate, term()}}
    @callback after_commit(nil | term(), Jido.Plugin.Context.Commit.t(), keyword()) ::
                :ok | {:error, term()}
    @callback await_ready(term(), keyword()) :: :ok | {:error, term()}
    @callback before_commit(nil | term(), Jido.Plugin.Context.Commit.t(), keyword()) ::
                :ok | {:error, term()} | {:with_checkpoint, term()}
    @callback child_spec(Jido.Plugin.Init.t()) :: Supervisor.child_spec()
    @callback directives(keyword()) :: [module()] | {:error, term()}
    @callback dispatch(nil | term(), struct(), Jido.Plugin.Context.directive_t(), keyword()) ::
                :ok | {:error, term()}
    @callback dump(term(), Jido.Plugin.Context.Persistence.t(), keyword()) ::
                {:error, term()} | {:ok, term()}
    @callback init_state(keyword()) :: {:error, term()} | {:ok, term()}
    @callback load(term(), Jido.Plugin.Context.Persistence.t(), keyword()) ::
                {:error, term()} | {:ok, term()}
    @callback prepare(Jido.Agent.Plugin.Preparation.t(), keyword()) ::
                {:error, term()} | {:ok, term()}
    @callback prepare_outbound(
                nil | term(),
                Jido.Signal.t(),
                Jido.Plugin.Context.signal_t(),
                keyword()
              ) :: {:error, term()} | {:ok, Jido.Signal.t()}
    @callback prepare_route_input(map(), map(), map(), keyword()) :: {:error, term()} | {:ok, map()}
    @callback reduce(Jido.Agent.Plugin.Reduction.t(), keyword()) :: {:error, term()} | {:ok, term()}
    @callback select_route(Jido.Agent.Plugin.RouteSelection.t(), keyword()) ::
                :default | {:error, term()} | {:ok, atom()}
    @callback state_spec(keyword()) :: state_spec() | {:error, term()}
    @callback validate_options(keyword()) :: :ok | {:error, term()}
    @macro __using__: 1
    @optional_callbacks admit: 3
    @optional_callbacks after_commit: 3
    @optional_callbacks await_ready: 2
    @optional_callbacks before_commit: 3
    @optional_callbacks child_spec: 1
    @optional_callbacks directives: 1
    @optional_callbacks dispatch: 4
    @optional_callbacks dump: 3
    @optional_callbacks init_state: 1
    @optional_callbacks load: 3
    @optional_callbacks prepare: 2
    @optional_callbacks prepare_outbound: 4
    @optional_callbacks prepare_route_input: 4
    @optional_callbacks reduce: 2
    @optional_callbacks select_route: 2
    @optional_callbacks state_spec: 1
    @optional_callbacks validate_options: 1
    @type declaration() :: module() | {module(), map()}
    @type state_spec() :: :none | {atom(), Jido.Joi.schema()}
  end

  public_api Jido.Plugin.Audit do
    @function record: 2
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec normalize(map()) :: {:error, term()} | {:ok, map()}
    @spec record(term(), atom(), [record_option()]) :: Jido.Plugin.Audit.Record.t()
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
    @type plugin_option() :: {:max_entries, pos_integer()}
    @type record_option() ::
            {:at, nil | non_neg_integer()} | {:id, String.t() | nil} | {:metadata, map()}
  end

  public_api Jido.Plugin.Audit.Record do
    @spec validate(term()) :: {:error, term()} | {:ok, t()}
    @struct at: :required, event: :required, id: :required, metadata: :optional, outcome: :required
    @type t() :: %Jido.Plugin.Audit.Record{
            at: integer(),
            event: any(),
            id: binary(),
            metadata: map(),
            outcome: atom()
          }
  end

  public_api Jido.Plugin.BehaviorTree do
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Plugin.Blackboard.Client do
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec normalize(map()) :: {:error, term()} | {:ok, map()}
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Plugin.Blackboard.Client.Patch do
    @spec schema() :: Jido.Joi.schema()
    @struct delete: :optional, put: :optional, request_id: :required, revision: :required
    @type t() :: %Jido.Plugin.Blackboard.Client.Patch{
            delete: [binary()],
            put: map(),
            request_id: binary(),
            revision: binary()
          }
  end

  public_api Jido.Plugin.Blackboard.Server do
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec normalize(map()) :: {:error, term()} | {:ok, map()}
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Plugin.Bus.Client do
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec normalize(map()) :: {:error, term()} | {:ok, map()}
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
    @type option() ::
            {:bus, Jido.Signal.Bus.server()}
            | {:durable, Jido.Signal.Bus.durable_id() | nil}
            | {:jido, atom() | nil}
            | {:path, Jido.Signal.Bus.path()}
            | {:retry_delay_ms, pos_integer()}
            | {:start_from, nil | start_position()}
            | {:timeout, pos_integer()}
    @type start_position() :: :current | :origin | non_neg_integer()
  end

  public_api Jido.Plugin.Bus.ReceiptClient do
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec normalize(map()) :: {:error, term()} | {:ok, map()}
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Plugin.Bus.DSL do
    @macro signal_bus: 1
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec id() :: String.t()
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Plugin.Bus.Manager do
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec normalize(map()) :: {:error, term()} | {:ok, map()}
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Plugin.Config do
    @spec env(String.t()) :: env_reference()
    @spec resolve(term()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, term()}
    @type env_reference() :: {:env, String.t()}
  end

  public_api Jido.Plugin.Context do
    @spec schema(phase()) :: Jido.Joi.schema()
    @struct agent_id: :required,
            effect_deadline: :optional,
            effective_signal: :required,
            jido: :optional,
            partition: :optional,
            phase: :required,
            plugin_state: :required,
            source_signal: :required,
            state_version: :required,
            target: :optional,
            turn_context: :optional,
            turn_id: :required
    @type directive_t() :: %Jido.Plugin.Context{
            agent_id: term(),
            effect_deadline: term(),
            effective_signal: term(),
            jido: term(),
            partition: term(),
            phase: :directive,
            plugin_state: term(),
            source_signal: term(),
            state_version: term(),
            target: nil,
            turn_context: term(),
            turn_id: term()
          }
    @type phase() :: :directive | :signal
    @type signal_t() :: %Jido.Plugin.Context{
            agent_id: term(),
            effect_deadline: term(),
            effective_signal: term(),
            jido: term(),
            partition: term(),
            phase: :signal,
            plugin_state: term(),
            source_signal: term(),
            state_version: term(),
            target: term(),
            turn_context: term(),
            turn_id: term()
          }
    @type t() :: %Jido.Plugin.Context{
            agent_id: String.t(),
            effect_deadline: integer() | nil,
            effective_signal: Jido.Signal.t(),
            jido: atom() | nil,
            partition: nil | term(),
            phase: phase(),
            plugin_state: term(),
            source_signal: Jido.Signal.t(),
            state_version: non_neg_integer(),
            target: nil | term(),
            turn_context: map(),
            turn_id: String.t()
          }
  end

  public_api Jido.Plugin.Context.Admission do
    @struct agent_id: :required,
            agent_module: :required,
            caller_context: :required,
            jido_persistence?: :optional,
            plugin: :required,
            plugin_state: :required,
            prepared_input: :required,
            signal: :required,
            state_version: :required
    @type t() :: %Jido.Plugin.Context.Admission{
            agent_id: String.t(),
            agent_module: module(),
            caller_context: map(),
            jido_persistence?: boolean(),
            plugin: module(),
            plugin_state: term(),
            prepared_input: term(),
            signal: Jido.Signal.t(),
            state_version: non_neg_integer()
          }
  end

  public_api Jido.Plugin.Context.Commit do
    @struct agent_id: :required,
            agent_module: :required,
            candidate_state: :optional,
            jido: :optional,
            jido_persistence?: :optional,
            partition: :optional,
            plugin: :required,
            plugin_state: :required,
            runtime_input: :optional,
            state_version: :required,
            turn_id: :required
    @type t() :: %Jido.Plugin.Context.Commit{
            agent_id: String.t(),
            agent_module: module(),
            candidate_state: map() | nil,
            jido: atom() | nil,
            jido_persistence?: boolean(),
            partition: term(),
            plugin: module(),
            plugin_state: term(),
            runtime_input: term(),
            state_version: non_neg_integer(),
            turn_id: String.t()
          }
  end

  public_api Jido.Plugin.Context.Persistence do
    @spec schema() :: Jido.Joi.schema()
    @spec validate(term()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, t()}
    @struct direction: :required,
            plugin: :required,
            plugin_vsn: :required,
            reason: :required,
            record_format: :required
    @type t() :: %Jido.Plugin.Context.Persistence{
            direction: :dump | :load,
            plugin: module(),
            plugin_vsn: integer(),
            reason: any(),
            record_format: integer()
          }
  end

  public_api Jido.Plugin.EctoState do
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec update(map()) :: struct()
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Plugin.EctoState.Update do
    @struct attrs: :required
    @type t() :: %Jido.Plugin.EctoState.Update{attrs: map()}
  end

  public_api Jido.Plugin.FSM do
    @macro state_machine: 1
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
    @type config() :: %{
            definition_vsn: pos_integer(),
            initial: machine_state(),
            terminal: [machine_state()],
            transitions: [transition()]
          }
    @type machine_state() :: atom()
    @type owned_state() :: %{definition_vsn: pos_integer(), current: machine_state()}
    @type transition() :: %{name: atom(), from: machine_state(), route: atom(), to: machine_state()}
  end

  public_api Jido.Plugin.Membership do
    @spec complete?(map(), non_neg_integer()) :: boolean()
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec normalize(map()) :: {:error, term()} | {:ok, map()}
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Plugin.InferenceBudget do
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec normalize(map()) :: {:error, term()} | {:ok, map()}
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
    @spec with_run(keyword(), (map() -> result)) :: {result, map()} when result: term()
  end

  public_api Jido.Plugin.InferenceRecording do
    @opaque session: 0
    @spec bind(map(), session(), String.t()) :: map()
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec normalize(map()) :: {:error, term()} | {:ok, map()}
    @spec record((session() -> result)) :: {:error, term()} | {:ok, result, fixture()}
          when result: term()
    @spec replay(fixture(), (session() -> result)) :: {:error, term()} | {:ok, result}
          when result: term()
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
    @type fixture() :: map()
  end

  public_api Jido.Plugin.Init do
    @spec schema() :: Jido.Joi.schema()
    @struct agent_id: :required,
            agent_server: :required,
            jido: :optional,
            module: :required,
            options: :optional,
            partition: :optional,
            plugin_state: :optional,
            state_version: :optional
    @type t() :: %Jido.Plugin.Init{
            agent_id: binary(),
            agent_server: any(),
            jido: atom() | nil,
            module: module(),
            options: [{atom(), any()}],
            partition: any() | nil,
            plugin_state: any() | nil,
            state_version: integer()
          }
  end

  public_api Jido.Plugin.Input do
    @struct prepared: :optional, revalidate: :optional, runtime: :optional
    @type t() :: %Jido.Plugin.Input{prepared: term(), revalidate: term(), runtime: term()}
  end

  public_api Jido.Plugin.OpenWorkflow do
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Plugin.Regulator do
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Plugin.SensorManager do
    @function start: 2
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec normalize(map()) :: {:error, term()} | {:ok, map()}
    @spec start(term(), module(), map()) :: Jido.Plugin.SensorManager.Start.t()
    @spec stop(term()) :: Jido.Plugin.SensorManager.Stop.t()
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
    @type option() :: {:retry_delay_ms, 1..4_294_967_295}
  end

  public_api Jido.Plugin.SensorManager.Init do
    @spec schema() :: Jido.Joi.schema()
    @struct agent_id: :required,
            agent_server: :required,
            config: :optional,
            jido: :optional,
            module: :required,
            partition: :optional,
            tag: :required
    @type t() :: %Jido.Plugin.SensorManager.Init{
            agent_id: binary(),
            agent_server: pid(),
            config: map(),
            jido: atom() | nil,
            module: module(),
            partition: any() | nil,
            tag: any()
          }
  end

  public_api Jido.Plugin.SensorManager.Start do
    @spec validate(t()) :: {:error, term()} | {:ok, t()}
    @struct config: :optional, sensor: :required, tag: :required
    @type t() :: %Jido.Plugin.SensorManager.Start{config: map(), sensor: module(), tag: any()}
  end

  public_api Jido.Plugin.SensorManager.Stop do
    @spec validate(t()) :: {:error, term()} | {:ok, t()}
    @struct tag: :required
    @type t() :: %Jido.Plugin.SensorManager.Stop{tag: any()}
  end

  public_api Jido.Plugin.Statechart do
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Plugin.Statechart.Route do
    @spec authoring_contract() :: map()
    @spec description() :: String.t() | nil
    @spec name() :: String.t()
    @spec output_schema() :: Jido.Action.schema()
    @spec run(map(), map()) :: Jido.Action.result()
    @spec schema() :: Jido.Action.schema()
    @spec validate_output(Jido.Action.Output.t() | map()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Action.Output.t() | map()}
    @spec validate_params(term()) :: {:error, term()} | {:ok, map()}
  end

  public_api Jido.Plugin.Timer do
    @function cron: 3
    @function every: 3
    @spec cancel(term()) :: Jido.Plugin.Timer.Cancel.t()
    @spec cron(term(), String.t(), Jido.Signal.t(), [cron_option()]) :: Jido.Plugin.Timer.Cron.t()
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec every(term(), pos_integer(), Jido.Signal.t(), [every_option()]) ::
            Jido.Plugin.Timer.Every.t()
    @spec id() :: String.t()
    @spec lower(map(), map()) :: {:error, term()} | {:ok, map()}
    @spec next_occurrence(String.t(), String.t(), DateTime.t()) ::
            {:error, term()} | {:ok, DateTime.t()}
    @spec normalize(map()) :: {:error, term()} | {:ok, map()}
    @spec occurrence_signal(Jido.Signal.t(), term(), term(), nil | non_neg_integer(), DateTime.t()) ::
            {:error, term()} | {:ok, Jido.Signal.t()}
    @spec pause(term()) :: Jido.Plugin.Timer.Pause.t()
    @spec resume(term()) :: Jido.Plugin.Timer.Resume.t()
    @spec schedule(non_neg_integer(), Jido.Signal.t()) :: Jido.Plugin.Timer.Schedule.t()
    @spec status(map(), term()) :: {:error, :not_found} | {:ok, status()}
    @spec verify(map(), map()) :: :ok | {:error, term()}
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
    @type cron_option() :: {:generation, 0..2_147_483_647 | nil} | {:timezone, String.t() | nil}
    @type every_option() :: {:generation, 0..2_147_483_647 | nil}
    @type option() ::
            {:delivery_adapter, module()}
            | {:interval, pos_integer()}
            | {:retry_delay_ms, 1..4_294_967_295}
            | {:signal_data, map()}
            | {:signal_type, String.t()}
            | {:source, String.t()}
            | {:time_scale, module()}
    @type status() :: %{
            kind: :cron | :every,
            status: :active | :paused,
            generation: 0..2_147_483_647 | nil
          }
  end

  public_api Jido.Plugin.Timer.Cancel do
    @spec validate(t()) :: {:error, term()} | {:ok, t()}
    @struct job_id: :required
    @type t() :: %Jido.Plugin.Timer.Cancel{job_id: any()}
  end

  public_api Jido.Plugin.Timer.Cron do
    @spec validate(t()) :: {:error, term()} | {:ok, t()}
    @struct cron: :required,
            generation: :optional,
            job_id: :required,
            signal: :required,
            timezone: :optional
    @type t() :: %Jido.Plugin.Timer.Cron{
            cron: binary(),
            generation: integer() | nil | nil,
            job_id: any(),
            signal: %Jido.Signal{
              data: term(),
              data_base64?: term(),
              data_present?: term(),
              datacontenttype: term(),
              dataschema: term(),
              extensions: term(),
              id: term(),
              source: term(),
              specversion: term(),
              subject: term(),
              time: term(),
              type: term()
            },
            timezone: binary() | nil | nil
          }
  end

  public_api Jido.Plugin.Timer.DSL do
    @macro schedules: 1
    @spec decode_authoring_data(term(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec derive_routes(map()) :: [map()]
    @spec encode_authoring_data(map(), Jido.Catalog.source()) :: {:error, term()} | {:ok, term()}
    @spec endpoint_kinds() :: [atom()]
    @spec endpoints(map()) :: [map()]
    @spec id() :: String.t()
    @spec verify_connection(map(), map()) :: :ok | {:error, term()}
    @spec vsn() :: pos_integer()
  end

  public_api Jido.Plugin.Timer.DeliveryAdapter do
    @callback reconcile(context(), recurring_definitions()) :: :ok | {:error, term()}
    @callback schedule(context(), non_neg_integer(), Jido.Signal.t()) :: :ok | {:error, term()}
    @type context() :: %{
            :agent_id => String.t(),
            :jido => atom() | nil,
            :partition => term(),
            :scope => term(),
            :state_version => non_neg_integer(),
            optional(:turn_id) => String.t() | nil
          }
    @type recurring_definition() :: %{
            :cron_expression => String.t(),
            :message => Jido.Signal.t(),
            :timezone => String.t(),
            optional(:generation) => 0..2_147_483_647
          }
    @type recurring_definitions() :: %{optional(term()) => recurring_definition()}
  end

  public_api Jido.Plugin.Timer.Every do
    @spec validate(t()) :: {:error, term()} | {:ok, t()}
    @struct generation: :optional, interval_ms: :required, job_id: :required, signal: :required
    @type t() :: %Jido.Plugin.Timer.Every{
            generation: integer() | nil | nil,
            interval_ms: integer(),
            job_id: any(),
            signal: %Jido.Signal{
              data: term(),
              data_base64?: term(),
              data_present?: term(),
              datacontenttype: term(),
              dataschema: term(),
              extensions: term(),
              id: term(),
              source: term(),
              specversion: term(),
              subject: term(),
              time: term(),
              type: term()
            }
          }
  end

  public_api Jido.Plugin.Timer.Occurrence do
    @spec from_signal(Jido.Signal.t()) :: {:error, term()} | {:ok, t()}
    @spec schema() :: Jido.Joi.schema()
    @struct generation: :required, id: :required, scheduled_at: :required
    @type t() :: %Jido.Plugin.Timer.Occurrence{
            generation: integer(),
            id: binary(),
            scheduled_at: binary()
          }
  end

  public_api Jido.Plugin.Timer.Pause do
    @spec validate(t()) :: {:error, term()} | {:ok, t()}
    @struct job_id: :required
    @type t() :: %Jido.Plugin.Timer.Pause{job_id: any()}
  end

  public_api Jido.Plugin.Timer.Resume do
    @spec validate(t()) :: {:error, term()} | {:ok, t()}
    @struct job_id: :required
    @type t() :: %Jido.Plugin.Timer.Resume{job_id: any()}
  end

  public_api Jido.Plugin.Timer.Schedule do
    @spec validate(t()) :: {:error, term()} | {:ok, t()}
    @struct delay_ms: :required, signal: :required
    @type t() :: %Jido.Plugin.Timer.Schedule{
            delay_ms: integer(),
            signal: %Jido.Signal{
              data: term(),
              data_base64?: term(),
              data_present?: term(),
              datacontenttype: term(),
              dataschema: term(),
              extensions: term(),
              id: term(),
              source: term(),
              specversion: term(),
              subject: term(),
              time: term(),
              type: term()
            }
          }
  end

  public_api Jido.Plugin.Timer.Signal.Tick do
    @function new!: 0
    @function new!: 1
    @function new: 0
    @function new: 1
    @spec datacontenttype() :: String.t() | nil
    @spec dataschema() :: String.t() | nil
    @spec default_source() :: String.t() | nil
    @spec new!(term(), keyword() | map()) :: Jido.Signal.t() | no_return()
    @spec new(term(), keyword() | map()) ::
            {:error, String.t() | [Jido.Joi.error()]} | {:ok, Jido.Signal.t()}
    @spec schema() :: Jido.Joi.schema()
    @spec type() :: String.t()
    @spec validate_data(term()) :: Jido.Joi.result()
  end
end
