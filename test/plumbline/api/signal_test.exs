# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.SignalTest do
  use Plumbline.APICase, async: true

  public_api Jido.Signal do
    @function new!: 2
    @function new: 2
    @macro __using__: 1
    @spec defined?(term()) :: boolean()
    @spec delete_context(t(), String.t() | atom()) :: t()
    @spec get_context(t(), String.t() | atom()) :: context_value() | nil
    @spec list_context(t()) :: [String.t()]
    @spec new!(String.t(), term(), keyword() | map()) :: no_return() | t()
    @spec new!(keyword() | map()) :: no_return() | t()
    @spec new(String.t(), term(), keyword() | map()) :: {:error, String.t()} | {:ok, t()}
    @spec new(keyword() | map()) :: {:error, String.t()} | {:ok, t()}
    @spec put_context(t(), String.t() | atom(), context_value()) :: {:error, String.t()} | {:ok, t()}
    @spec schema() :: Jido.Joi.schema()
    @struct data: :optional,
            data_base64?: :optional,
            data_present?: :optional,
            datacontenttype: :optional,
            dataschema: :optional,
            extensions: :optional,
            id: :required,
            source: :required,
            specversion: :optional,
            subject: :optional,
            time: :optional,
            type: :required
    @type context_value() :: -2_147_483_648..2_147_483_647 | binary() | boolean()
    @type t() :: %Jido.Signal{
            data: any() | nil,
            data_base64?: boolean() | nil,
            data_present?: boolean() | nil,
            datacontenttype: binary() | nil | nil,
            dataschema: binary() | nil | nil,
            extensions: map() | nil,
            id: binary(),
            source: binary(),
            specversion: binary() | nil,
            subject: binary() | nil | nil,
            time: binary() | nil | nil,
            type: binary()
          }
  end

  public_api Jido.Signal.Boundary do
    @function preview: 1
    @function preview: 2
    @spec preview(term(), profile(), keyword()) :: String.t()
    @spec sanitize(term(), profile()) :: term()
    @type profile() :: :telemetry | :transport
  end

  public_api Jido.Signal.Bus do
    @function replay: 1
    @function replay: 2
    @function subscribe: 2
    @function unsubscribe: 2
    @function via_tuple: 1
    @function whereis: 1
    @spec ack(server(), durable_id(), non_neg_integer()) :: :ok | {:error, term()}
    @spec child_spec(keyword()) :: Supervisor.child_spec()
    @spec delete_subscription(server(), subscription_id()) :: :ok | {:error, term()}
    @spec publish(server(), [Jido.Signal.t()]) ::
            {:error, term()} | {:ok, [Jido.Signal.Bus.RecordedSignal.t()]}
    @spec replay(server(), path(), keyword()) ::
            {:error, term()} | {:ok, [Jido.Signal.Bus.RecordedSignal.t()]}
    @spec start_link(keyword()) :: GenServer.on_start()
    @spec subscribe(server(), path(), keyword()) :: {:error, term()} | {:ok, subscription_id()}
    @spec unsubscribe(server(), subscription_id(), keyword()) :: :ok | {:error, term()}
    @spec via_tuple(server(), keyword()) :: {:via, Registry, {module(), term()}}
    @spec whereis(server(), keyword()) :: {:error, :not_found} | {:ok, pid()}
    @type durable_id() :: String.t()
    @type path() :: Jido.Signal.Router.path()
    @type selector() :: [source: String.t(), subject: String.t()]
    @type server() :: atom() | binary() | pid() | {name :: atom() | binary(), registry :: module()}
    @type subscription_id() :: String.t()
  end

  public_api Jido.Signal.Bus.RecordedSignal do
    @spec schema() :: Jido.Joi.schema()
    @struct created_at: :required,
            cursor: :required,
            id: :required,
            signal: :required,
            type: :required
    @type t() :: %Jido.Signal.Bus.RecordedSignal{
            created_at: any(),
            cursor: integer(),
            id: binary(),
            signal: any(),
            type: binary()
          }
  end

  public_api Jido.Signal.Bus.Store do
    @callback append([stored_record()], state()) :: {:error, term()} | {:ok, state()}
    @callback delete_subscription(subscription_id(), state()) :: {:error, term()} | {:ok, state()}
    @callback init(keyword()) :: {:error, term()} | {:ok, state()}
    @callback latest_cursor(state()) :: {:error, term()} | {:ok, non_neg_integer()}
    @callback list_subscriptions(state()) :: {:error, term()} | {:ok, [subscription()]}
    @callback put_subscription(subscription(), state()) :: {:error, term()} | {:ok, state()}
    @callback read(keyword(), state()) :: {:error, term()} | {:ok, [stored_record()]}
    @callback settle(state()) :: :ok | {:error, term()}
    @optional_callbacks settle: 1
    @type state() :: term()
    @type stored_record() :: %{required(String.t()) => term()}
    @type subscription() :: %{required(String.t()) => term()}
    @type subscription_id() :: String.t()
  end

  public_api Jido.Signal.Bus.Store.Memory do
  end

  public_api Jido.Signal.Catalog do
    @function decode: 2
    @opaque t: 0
    @spec decode(t(), binary() | map(), keyword()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Signal.t()}
    @spec new!([module()]) :: no_return() | t()
    @spec new([module()]) :: {:error, Jido.Error.ValidationError.t()} | {:ok, t()}
    @spec validate(t(), Jido.Signal.t()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Signal.t()}
    @struct definitions: :required
  end

  public_api Jido.Signal.Codec do
    @function deserialize: 1
    @function serialize!: 1
    @function serialize: 1
    @spec deserialize(binary(), keyword()) ::
            {:error, term()} | {:ok, Jido.Signal.t() | [Jido.Signal.t()]}
    @spec from_map(map()) :: {:error, String.t()} | {:ok, Jido.Signal.t()}
    @spec serialize!(Jido.Signal.t() | [Jido.Signal.t()], keyword()) :: binary() | no_return()
    @spec serialize(Jido.Signal.t() | [Jido.Signal.t()], keyword()) ::
            {:error, term()} | {:ok, binary()}
    @spec to_map(Jido.Signal.t()) :: map()
    @type format() :: :erlang_term | :json
  end

  public_api Jido.Signal.Context do
    @function ensure_trace: 1
    @spec delete(Jido.Signal.t(), String.t() | atom()) :: Jido.Signal.t()
    @spec delete_trace(Jido.Signal.t()) :: Jido.Signal.t()
    @spec ensure_trace(Jido.Signal.t(), keyword()) ::
            {:error, :invalid_trace_context} | {:ok, Jido.Signal.t(), Jido.Trace.t()}
    @spec get(Jido.Signal.t(), String.t() | atom()) :: nil | value()
    @spec get_trace(Jido.Signal.t()) :: Jido.Trace.t() | nil
    @spec names(Jido.Signal.t()) :: [name()]
    @spec normalize(map()) :: {:error, String.t()} | {:ok, t()}
    @spec put(Jido.Signal.t(), String.t() | atom(), value()) ::
            {:error, String.t()} | {:ok, Jido.Signal.t()}
    @spec put_trace(Jido.Signal.t(), Jido.Trace.t()) ::
            {:error, :invalid_args | :invalid_trace_context} | {:ok, Jido.Signal.t()}
    @spec trace_names() :: [String.t()]
    @type int32() :: -2_147_483_648..2_147_483_647
    @type name() :: String.t()
    @type t() :: %{optional(name()) => value()}
    @type value() :: binary() | boolean() | int32()
  end

  public_api Jido.Signal.Dispatch do
    @spec dispatch(Jido.Signal.t(), dispatch_configs()) :: :ok | {:error, term()}
    @spec validate_opts(dispatch_configs()) :: {:error, term()} | {:ok, dispatch_configs()}
    @type adapter() :: :bus | :http | :logger | :named | :noop | :pid | :pubsub | module() | nil
    @type dispatch_config() :: {adapter(), keyword()}
    @type dispatch_configs() :: [dispatch_config()] | dispatch_config()
  end

  public_api Jido.Signal.Dispatch.Adapter do
    @callback deliver(Jido.Signal.t(), keyword()) :: :ok | {:error, term()}
    @callback options_schema() :: Jido.Joi.schema()
  end

  public_api Jido.Signal.Dispatch.Bus do
    @spec deliver(Jido.Signal.t(), delivery_opts()) :: :ok | {:error, delivery_error()}
    @type delivery_error() :: :bus_not_found | term()
    @type delivery_opts() :: [target: delivery_target(), jido: module() | nil]
    @type delivery_target() :: atom()
  end

  public_api Jido.Signal.Dispatch.Http do
    @type delivery_error() ::
            :timeout
            | {:http_status, non_neg_integer()}
            | {:serialization, term()}
            | {:transport, term()}
    @type delivery_opts() :: [url: String.t(), headers: [header()], timeout: pos_integer()]
    @type header() :: {String.t(), String.t()}
  end

  public_api Jido.Signal.Dispatch.LoggerAdapter do
    @spec deliver(Jido.Signal.t(), Keyword.t()) :: :ok
  end

  public_api Jido.Signal.Dispatch.PidAdapter do
    @type delivery_mode() :: :async | :sync
    @type delivery_opts() :: [
            target: delivery_target(),
            delivery_mode: delivery_mode(),
            timeout: 1..4_294_967_295,
            message_format: message_format()
          ]
    @type delivery_target() :: pid() | {:name, atom()}
    @type message_format() :: (Jido.Signal.t() -> term())
  end

  public_api Jido.Signal.Dispatch.PubSub do
    @spec deliver(Jido.Signal.t(), delivery_opts()) :: :ok | {:error, delivery_error()}
    @type delivery_error() :: :pubsub_not_found | term() | {:missing_dependency, :phoenix_pubsub}
    @type delivery_opts() :: [target: delivery_target(), topic: String.t()]
    @type delivery_target() :: atom()
  end

  public_api Jido.Signal.Router do
    @function new!: 0
    @function new!: 1
    @function new: 0
    @function new: 1
    @macro __using__: 1
    @opaque t: 0
    @spec add(
            t(),
            Jido.Signal.Router.Route.t()
            | [Jido.Signal.Router.Route.t()]
            | [route_spec()]
            | route_spec()
          ) :: {:error, term()} | {:ok, t()}
    @spec count(t()) :: non_neg_integer()
    @spec empty?(t()) :: boolean()
    @spec filter([Jido.Signal.t()] | term(), String.t() | term()) :: [Jido.Signal.t()]
    @spec has_route?(t(), term()) :: boolean()
    @spec list(t()) :: {:ok, [Jido.Signal.Router.Route.t()]}
    @spec matches?(String.t() | term(), String.t() | term()) :: boolean()
    @spec merge(t(), [Jido.Signal.Router.Route.t()] | [route_spec()] | t()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, t()}
    @spec new!([Jido.Signal.Router.Route.t()] | [route_spec()] | nil | route_spec(), new_opts()) ::
            t()
    @spec new([Jido.Signal.Router.Route.t()] | [route_spec()] | nil | route_spec(), new_opts()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, t()}
    @spec normalize(
            Jido.Signal.Router.Route.t()
            | [Jido.Signal.Router.Route.t()]
            | [route_spec()]
            | route_spec()
          ) :: {:error, term()} | {:ok, [Jido.Signal.Router.Route.t()]}
    @spec path(term()) :: {:error, term()} | {:ok, String.t()}
    @spec remove(t(), [path()] | path()) :: {:error, term()} | {:ok, t()}
    @spec route(t(), Jido.Signal.t()) :: {:error, term()} | {:ok, [term()]}
    @spec validate(Jido.Signal.Router.Route.t() | [Jido.Signal.Router.Route.t()]) ::
            {:error, term()} | {:ok, Jido.Signal.Router.Route.t() | [Jido.Signal.Router.Route.t()]}
    @type match() :: (Jido.Signal.t() -> boolean()) | {module(), atom(), list()}
    @type new_opts() :: keyword()
    @type path() :: String.t() | module()
    @type priority() :: -100..100
    @type route_spec() ::
            {path(), match(), target(), priority()}
            | {path(), match(), target()}
            | {path(), target(), priority()}
            | {path(), target()}
    @type target() :: term()
  end

  public_api Jido.Signal.Router.Route do
    @spec schema() :: Jido.Joi.schema()
    @struct match: :optional, path: :required, priority: :optional, target: :required
    @type match() :: (Jido.Signal.t() -> boolean()) | {module(), atom(), list()}
    @type t() :: %Jido.Signal.Router.Route{
            match: match() | nil,
            path: String.t(),
            priority: -100..100,
            target: term()
          }
  end
end
