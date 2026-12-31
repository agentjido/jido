# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.AgentTest do
  use Plumbline.APICase, async: true

  public_api Jido.Agent do
    @callback checkpoint(instance(), map()) :: {:error, term()} | {:ok, map()}
    @callback initialize(state :: map(), context :: map()) :: {:error, term()} | {:ok, map()}
    @callback restore(map(), map()) :: {:error, term()} | {:ok, instance()}
    @function instantiate!: 1
    @function instantiate: 1
    @macro __using__: 1
    @optional_callbacks checkpoint: 2
    @optional_callbacks initialize: 2
    @optional_callbacks restore: 2
    @spec build_signal(map(), String.t(), map()) :: {:error, term()} | {:ok, Jido.Signal.t()}
    @spec cmd(instance(), Jido.Signal.t()) :: command_result()
    @spec cmd(instance(), Jido.Signal.t(), keyword()) :: command_result()
    @spec define!(map()) :: definition() | no_return()
    @spec define(map()) :: {:error, term()} | {:ok, definition()}
    @spec definition(module() | t()) :: definition()
    @spec definition?(term()) :: boolean()
    @spec instance?(term()) :: boolean()
    @spec instantiate!(definition() | module(), keyword() | map()) :: instance() | no_return()
    @spec instantiate(definition() | module(), keyword() | map()) ::
            {:error, term()} | {:ok, instance()}
    @spec schema(t()) :: Jido.Joi.schema()
    @spec set(instance(), keyword() | map()) :: {:error, Exception.t()} | {:ok, instance()}
    @spec validate(term()) :: {:error, term()} | {:ok, t()}
    @struct description: :optional,
            id: :optional,
            initial_state: :optional,
            metadata: :optional,
            module: :optional,
            name: :required,
            plugins: :optional,
            routes: :optional,
            schema: :optional,
            signal_source: :optional,
            state: :optional,
            topology: :optional,
            vsn: :optional
    @type command_result() ::
            {:error, term()}
            | {:handoff, instance(), Jido.Instruction.t(), [struct()]}
            | {:ok, instance(), [struct()]}
    @type definition() :: %Jido.Agent{
            description: term(),
            id: nil,
            initial_state: map(),
            metadata: term(),
            module: term(),
            name: term(),
            plugins: term(),
            routes: term(),
            schema: term(),
            signal_source: term(),
            state: nil,
            topology: term(),
            vsn: term()
          }
    @type instance() :: %Jido.Agent{
            description: term(),
            id: String.t(),
            initial_state: map(),
            metadata: term(),
            module: term(),
            name: term(),
            plugins: term(),
            routes: term(),
            schema: term(),
            signal_source: term(),
            state: map(),
            topology: term(),
            vsn: term()
          }
    @type t() :: %Jido.Agent{
            description: term(),
            id: term(),
            initial_state: term(),
            metadata: term(),
            module: term(),
            name: term(),
            plugins: term(),
            routes: term(),
            schema: term(),
            signal_source: term(),
            state: term(),
            topology: term(),
            vsn: term()
          }
  end

  public_api Jido.Agent.Address do
    @spec from_map!(term()) :: no_return() | t()
    @spec from_map(term()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, t()}
    @spec new!(keyword() | map() | t()) :: no_return() | t()
    @spec new(keyword() | map() | t()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, t()}
    @spec schema() :: Jido.Joi.schema()
    @spec to_map!(term()) :: map() | no_return()
    @spec to_map(term()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, map()}
    @spec validate(term()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, t()}
    @struct id: :required, namespace: :required, partition: :optional
    @type t() :: %Jido.Agent.Address{
            id: binary(),
            namespace: binary(),
            partition: binary() | nil | nil
          }
  end

  public_api Jido.Agent.Directive do
    @callback validate(directive :: struct()) :: {:error, term()} | {:ok, struct()}
    @function emit: 1
    @macro __using__: 1
    @spec emit(Jido.Signal.t() | String.t(), term()) ::
            Jido.Agent.Directive.Emit.t() | map() | {:error, term()}
    @spec reply(Jido.Signal.t()) :: Jido.Agent.Directive.Reply.t()
    @spec validate(struct()) :: {:error, term()} | {:ok, struct()}
    @type t() :: struct()
  end

  public_api Jido.Agent.Directive.Emit do
    @struct dispatch: :optional, signal: :required
    @type t() :: %Jido.Agent.Directive.Emit{dispatch: any() | nil, signal: any()}
  end

  public_api Jido.Agent.Directive.Reply do
    @struct signal: :required
    @type t() :: %Jido.Agent.Directive.Reply{signal: any()}
  end

  public_api Jido.Agent.Plugin do
    @type state_spec() :: :none | {atom(), Jido.Joi.schema()}
  end

  public_api Jido.Agent.Plugin.Preparation do
    @struct agent_id: :required,
            agent_module: :required,
            agent_state: :required,
            plugin: :required,
            plugin_state: :required,
            route_candidates: :required,
            signal: :required
    @type t() :: %Jido.Agent.Plugin.Preparation{
            agent_id: String.t(),
            agent_module: module(),
            agent_state: map(),
            plugin: module(),
            plugin_state: term(),
            route_candidates: [map()],
            signal: Jido.Signal.t()
          }
  end

  public_api Jido.Agent.Plugin.Reduction do
    @struct admission_token: :optional,
            agent_id: :required,
            agent_module: :required,
            candidate_state: :required,
            directives: :required,
            plugin: :required,
            plugin_state: :required,
            prepared_input: :required,
            signal: :required,
            state_before: :required
    @type t() :: %Jido.Agent.Plugin.Reduction{
            admission_token: term(),
            agent_id: String.t(),
            agent_module: module(),
            candidate_state: map(),
            directives: [struct()],
            plugin: module(),
            plugin_state: term(),
            prepared_input: term(),
            signal: Jido.Signal.t(),
            state_before: map()
          }
  end

  public_api Jido.Agent.Plugin.RouteSelection do
    @struct agent_id: :required,
            agent_module: :required,
            agent_state: :required,
            candidates: :required,
            plugin: :required,
            plugin_state: :required,
            prepared_input: :required,
            signal: :required
    @type t() :: %Jido.Agent.Plugin.RouteSelection{
            agent_id: String.t(),
            agent_module: module() | nil,
            agent_state: map(),
            candidates: [map()],
            plugin: module(),
            plugin_state: term(),
            prepared_input: term(),
            signal: Jido.Signal.t()
          }
  end

  public_api Jido.Agent.Route do
    @function normalize: 1
    @spec executable(term()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, %{kind: atom(), target: module()}}
    @spec normalize(term(), boolean()) :: {:error, term()} | {:ok, map()}
    @spec params(map(), term()) :: {:error, Jido.Error.ValidationError.t()} | {:ok, map()}
    @spec select([map()] | map(), String.t()) :: {:error, term()} | {:ok, map()}
    @type route_ref() :: String.t() | {String.t(), atom() | nil}
  end

  public_api Jido.Agent.Topology do
    @spec bind(map(), map(), function()) :: {:error, term()} | {:ok, [bound_member()]}
    @spec checks(map(), keyword(), function()) :: {:error, term()} | {:ok, [check()]}
    @spec connections_for(map(), endpoint(), String.t()) :: {:error, term()} | {:ok, [connection()]}
    @type bound_member() :: %{name: atom(), definition: map(), count: pos_integer(), state: map()}
    @type check() :: %{
            connection: connection(),
            status: :compatible | :unchecked,
            reason: :unknown_outputs | :wildcard_coverage | nil
          }
    @type connection() :: map()
    @type endpoint() :: map()
  end

  public_api Jido.Agent.View do
    @function project: 2
    @spec project(Jido.Agent.t() | module(), Jido.Catalog.t(), keyword()) ::
            {:error, term()} | {:ok, projection()}
    @type json_value() :: String.t() | [json_value()] | boolean() | nil | number() | projection()
    @type projection() :: %{required(String.t()) => json_value()}
  end
end
