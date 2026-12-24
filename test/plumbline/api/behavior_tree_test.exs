# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.BehaviorTreeTest do
  use Plumbline.APICase, async: true

  public_api Jido.BehaviorTree do
    @function blackboard: 0
    @function skill: 2
    @function skill: 3
    @spec blackboard(map()) :: Jido.BehaviorTree.Blackboard.t()
    @spec new(Jido.BehaviorTree.Node.t()) :: Jido.BehaviorTree.Tree.t()
    @spec skill(String.t(), Jido.BehaviorTree.Tree.t(), String.t(), keyword()) ::
            Jido.BehaviorTree.Skill.t()
    @spec start_agent(keyword()) :: {:error, term()} | {:ok, pid()}
    @spec tick() :: Jido.BehaviorTree.Tick.t()
    @spec tick(Jido.BehaviorTree.Blackboard.t()) :: Jido.BehaviorTree.Tick.t()
    @spec tick(Jido.BehaviorTree.Tree.t(), Jido.BehaviorTree.Tick.t()) ::
            {Jido.BehaviorTree.Status.t(), Jido.BehaviorTree.Tree.t()}
  end

  public_api Jido.BehaviorTree.Agent do
    @function child_spec: 1
    @function get: 2
    @spec blackboard(pid()) :: Jido.BehaviorTree.Blackboard.t()
    @spec directives(pid()) :: [Jido.Agent.Directive.t()]
    @spec get(pid(), term(), term()) :: term()
    @spec halt(pid()) :: :ok
    @spec jido_agent(pid()) :: Jido.Agent.t() | nil
    @spec mode(pid()) :: mode()
    @spec put(pid(), term(), term()) :: :ok
    @spec replace_root(pid(), Jido.BehaviorTree.Node.t()) :: :ok
    @spec set_mode(pid(), mode()) :: :ok | {:error, Jido.BehaviorTree.Error.BehaviorTreeError.t()}
    @spec start_link(keyword()) :: GenServer.on_start()
    @spec status(pid()) :: :idle | Jido.BehaviorTree.Status.t()
    @spec tick(pid()) :: Jido.BehaviorTree.Status.t()
    @type mode() :: :auto | :manual
    @type state() :: %{
            tree: Jido.BehaviorTree.Tree.t(),
            blackboard: Jido.BehaviorTree.Blackboard.t(),
            jido_agent: Jido.Agent.t() | nil,
            last_directives: [Jido.Agent.Directive.t()],
            last_status: :idle | Jido.BehaviorTree.Status.t(),
            mode: mode(),
            interval: nil | non_neg_integer(),
            timer_ref: nil | reference(),
            tick_count: non_neg_integer()
          }
  end

  public_api Jido.BehaviorTree.Blackboard do
    @function get: 2
    @function new: 0
    @spec delete(t(), term()) :: t()
    @spec empty?(t()) :: boolean()
    @spec get(t(), term(), term()) :: term()
    @spec has_key?(t(), term()) :: boolean()
    @spec keys(t()) :: [term()]
    @spec merge(t(), map() | t()) :: t()
    @spec new(map()) :: t()
    @spec put(t(), term(), term()) :: t()
    @spec schema() :: Zoi.schema()
    @spec size(t()) :: non_neg_integer()
    @spec to_map(t()) :: map()
    @spec update(t(), term(), term(), (term() -> term())) :: t()
    @spec values(t()) :: [term()]
    @struct data: :optional
    @type t() :: %Jido.BehaviorTree.Blackboard{data: map()}
  end

  public_api Jido.BehaviorTree.DSL do
    @macro behavior_tree: 2
    @macro behavior_tree: 3
    @macro tree: 2
  end

  public_api Jido.BehaviorTree.Error do
    @function execution_error: 1
    @function node_error: 2
    @function splode_error?: 2
    @function traverse_errors: 2
    @function unwrap!: 1
    @function unwrap!: 2
    @function validation_error: 1
    @spec execution_error(String.t(), map()) :: Jido.BehaviorTree.Error.BehaviorTreeError.t()
    @spec node_error(String.t(), module(), map()) :: Jido.BehaviorTree.Error.BehaviorTreeError.t()
    @spec validation_error(String.t(), map()) :: Jido.BehaviorTree.Error.BehaviorTreeError.t()
    @type class() :: %{
            :__struct__ => class_module(),
            :__exception__ => true,
            :errors => [t()],
            :class => error_class(),
            :bread_crumbs => [String.t()],
            :vars => Keyword.t(),
            :stacktrace => Splode.Stacktrace.t() | nil,
            :context => map(),
            optional(atom()) => any()
          }
    @type class_module() :: Execution | Invalid | Splode.Error.Unknown
    @type error_class() :: :execution | :invalid | :unknown
    @type t() :: %{
            :__struct__ => module(),
            :__exception__ => true,
            :class => error_class(),
            :bread_crumbs => [String.t()],
            :vars => Keyword.t(),
            :stacktrace => Splode.Stacktrace.t() | nil,
            :context => map(),
            optional(atom()) => any()
          }
  end

  public_api Jido.BehaviorTree.Error.BehaviorTreeError do
    @function exception: 0
    @spec exception(opts :: Keyword.t()) :: %Jido.BehaviorTree.Error.BehaviorTreeError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: term(),
            message: term(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
    @struct __exception__: :optional,
            bread_crumbs: :optional,
            class: :optional,
            details: :optional,
            message: :optional,
            path: :optional,
            splode: :optional,
            stacktrace: :optional,
            vars: :optional
    @type t() :: %Jido.BehaviorTree.Error.BehaviorTreeError{
            __exception__: term(),
            bread_crumbs: term(),
            class: :execution | :invalid,
            details: map(),
            message: String.t(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
  end

  public_api Jido.BehaviorTree.Error.Execution do
    @function exception: 0
    @function message: 1
    @spec exception(opts :: Keyword.t()) :: %Jido.BehaviorTree.Error.Execution{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            errors: term(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
    @struct __exception__: :optional,
            bread_crumbs: :optional,
            class: :optional,
            errors: :optional,
            path: :optional,
            splode: :optional,
            stacktrace: :optional,
            vars: :optional
  end

  public_api Jido.BehaviorTree.Error.Invalid do
    @function exception: 0
    @function message: 1
    @spec exception(opts :: Keyword.t()) :: %Jido.BehaviorTree.Error.Invalid{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            errors: term(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
    @struct __exception__: :optional,
            bread_crumbs: :optional,
            class: :optional,
            errors: :optional,
            path: :optional,
            splode: :optional,
            stacktrace: :optional,
            vars: :optional
  end

  public_api Jido.BehaviorTree.Expression do
    @spec evaluate(t(), Jido.BehaviorTree.Tick.t()) :: {:error, Exception.t()} | {:ok, term()}
    @struct value: :required
    @type t() :: %Jido.BehaviorTree.Expression{value: term()}
  end

  public_api Jido.BehaviorTree.Node do
    @callback halt(node_state :: t()) :: t()
    @callback tick(node_state :: t(), tick :: Jido.BehaviorTree.Tick.t()) ::
                {Jido.BehaviorTree.Status.t(), t()}
    @callback tick_with_context(t(), Jido.BehaviorTree.Tick.t()) ::
                {Jido.BehaviorTree.Status.t(), t(), Jido.BehaviorTree.Tick.t()}
    @optional_callbacks tick_with_context: 2
    @spec execute_halt(t()) :: t()
    @spec execute_tick(t(), Jido.BehaviorTree.Tick.t()) :: {Jido.BehaviorTree.Status.t(), t()}
    @spec execute_tick_with_context(t(), Jido.BehaviorTree.Tick.t()) ::
            {Jido.BehaviorTree.Status.t(), t(), Jido.BehaviorTree.Tick.t()}
    @spec node?(term()) :: boolean()
    @type t() :: struct()
  end

  public_api Jido.BehaviorTree.Nodes.Action do
    @function new: 1
    @function new: 2
    @spec new(module(), Jido.BehaviorTree.Expression.t() | map(), map()) :: t()
    @spec schema() :: Zoi.schema()
    @struct action_module: :required, context: :optional, params: :optional, result: :optional
    @type t() :: %Jido.BehaviorTree.Nodes.Action{
            action_module: any(),
            context: any(),
            params: any(),
            result: any() | nil
          }
  end

  public_api Jido.BehaviorTree.Nodes.Condition do
    @spec new(Jido.BehaviorTree.Expression.t()) :: %Jido.BehaviorTree.Nodes.Condition{
            expression: term()
          }
    @struct expression: :required
    @type t() :: %Jido.BehaviorTree.Nodes.Condition{expression: Jido.BehaviorTree.Expression.t()}
  end

  public_api Jido.BehaviorTree.Nodes.Failer do
    @function schema: 0
    @spec new(Jido.BehaviorTree.Node.t()) :: t()
    @spec tick_with_context(t(), Jido.BehaviorTree.Tick.t()) ::
            {Jido.BehaviorTree.Status.t(), t(), Jido.BehaviorTree.Tick.t()}
    @struct child: :required
    @type t() :: %Jido.BehaviorTree.Nodes.Failer{child: any()}
  end

  public_api Jido.BehaviorTree.Nodes.Inverter do
    @function schema: 0
    @spec new(Jido.BehaviorTree.Node.t()) :: t()
    @spec tick_with_context(t(), Jido.BehaviorTree.Tick.t()) ::
            {Jido.BehaviorTree.Status.t(), t(), Jido.BehaviorTree.Tick.t()}
    @struct child: :required
    @type t() :: %Jido.BehaviorTree.Nodes.Inverter{child: any()}
  end

  public_api Jido.BehaviorTree.Nodes.Repeat do
    @spec new(Jido.BehaviorTree.Node.t(), pos_integer()) :: t()
    @spec schema() :: Zoi.schema()
    @spec tick_with_context(t(), Jido.BehaviorTree.Tick.t()) ::
            {Jido.BehaviorTree.Status.t(), t(), Jido.BehaviorTree.Tick.t()}
    @struct child: :required, count: :required, current_iteration: :optional
    @type t() :: %Jido.BehaviorTree.Nodes.Repeat{
            child: any(),
            count: integer(),
            current_iteration: integer()
          }
  end

  public_api Jido.BehaviorTree.Nodes.Selector do
    @function schema: 0
    @spec new([Jido.BehaviorTree.Node.t()]) :: t()
    @spec tick_with_context(t(), Jido.BehaviorTree.Tick.t()) ::
            {Jido.BehaviorTree.Status.t(), t(), Jido.BehaviorTree.Tick.t()}
    @struct children: :required, current_index: :optional
    @type t() :: %Jido.BehaviorTree.Nodes.Selector{children: [any()], current_index: integer()}
  end

  public_api Jido.BehaviorTree.Nodes.Sequence do
    @function schema: 0
    @spec new([Jido.BehaviorTree.Node.t()]) :: t()
    @spec tick_with_context(t(), Jido.BehaviorTree.Tick.t()) ::
            {Jido.BehaviorTree.Status.t(), t(), Jido.BehaviorTree.Tick.t()}
    @struct children: :required, current_index: :optional
    @type t() :: %Jido.BehaviorTree.Nodes.Sequence{children: [any()], current_index: integer()}
  end

  public_api Jido.BehaviorTree.Nodes.SetBlackboard do
    @spec new(atom(), term()) :: t()
    @spec new(map()) :: t()
    @spec schema() :: Zoi.schema()
    @spec tick_with_context(t(), Jido.BehaviorTree.Tick.t()) ::
            {Jido.BehaviorTree.Status.t(), t(), Jido.BehaviorTree.Tick.t()}
    @struct entries: :optional, updated_tick: :optional
    @type t() :: %Jido.BehaviorTree.Nodes.SetBlackboard{
            entries: %{optional(atom()) => any()},
            updated_tick: any() | nil
          }
  end

  public_api Jido.BehaviorTree.Nodes.Succeeder do
    @function schema: 0
    @spec new(Jido.BehaviorTree.Node.t()) :: t()
    @spec tick_with_context(t(), Jido.BehaviorTree.Tick.t()) ::
            {Jido.BehaviorTree.Status.t(), t(), Jido.BehaviorTree.Tick.t()}
    @struct child: :required
    @type t() :: %Jido.BehaviorTree.Nodes.Succeeder{child: any()}
  end

  public_api Jido.BehaviorTree.Nodes.Wait do
    @spec new(non_neg_integer()) :: t()
    @spec schema() :: Zoi.schema()
    @struct duration_ms: :required, start_time: :optional
    @type t() :: %Jido.BehaviorTree.Nodes.Wait{duration_ms: integer(), start_time: any() | nil}
  end

  public_api Jido.BehaviorTree.Skill do
    @function new: 2
    @function new: 3
    @spec new(String.t(), Jido.BehaviorTree.Tree.t(), String.t(), keyword()) :: t()
    @spec run(t(), map(), map()) :: {:error, term()} | {:ok, map()}
    @spec schema() :: Jido.Joi.schema()
    @spec to_tool(t()) :: map()
    @struct auto_mode: :optional,
            description: :optional,
            interval: :optional,
            name: :required,
            output_schema: :optional,
            schema: :optional,
            timeout: :optional,
            tree: :required
    @type t() :: %Jido.BehaviorTree.Skill{
            auto_mode: boolean(),
            description: binary(),
            interval: integer(),
            name: binary(),
            output_schema: any(),
            schema: any(),
            timeout: integer(),
            tree: any()
          }
  end

  public_api Jido.BehaviorTree.Status do
    @spec completed?(t()) :: boolean()
    @spec error?(t()) :: boolean()
    @spec failure?(t()) :: boolean()
    @spec from_action_result({:error, term()} | {:ok, term()}) :: t()
    @spec from_boolean(boolean()) :: :failure | :success
    @spec invert(t()) :: t()
    @spec running?(t()) :: boolean()
    @spec success?(t()) :: boolean()
    @type t() :: :failure | :running | :success | {:error, term()}
  end

  public_api Jido.BehaviorTree.Telemetry do
    @function start_link: 0
    @spec child_spec(keyword()) :: Supervisor.child_spec()
    @spec events() :: [[atom()]]
    @spec metrics() :: [Telemetry.Metrics.t()]
    @spec start_link(keyword()) :: GenServer.on_start()
  end

  public_api Jido.BehaviorTree.Tick do
    @function get: 2
    @function new: 0
    @function new_with_context: 2
    @function new_with_context: 3
    @spec append_directives(t(), list()) :: t()
    @spec apply_agent_update(t(), term(), list()) :: t()
    @spec elapsed_time(t()) :: integer()
    @spec get(t(), term(), term()) :: term()
    @spec increment_sequence(t()) :: t()
    @spec new(Jido.BehaviorTree.Blackboard.t()) :: t()
    @spec new(Jido.BehaviorTree.Blackboard.t(), DateTime.t(), non_neg_integer()) :: t()
    @spec new_with_context(Jido.BehaviorTree.Blackboard.t(), term(), list(), map()) :: t()
    @spec put(t(), term(), term()) :: t()
    @spec schema() :: Zoi.schema()
    @spec timed_out?(t(), non_neg_integer()) :: boolean()
    @spec update(t(), term(), term(), (term() -> term())) :: t()
    @spec update_agent(t(), term()) :: t()
    @spec update_blackboard(t(), Jido.BehaviorTree.Blackboard.t()) :: t()
    @struct agent: :optional,
            blackboard: :required,
            context: :optional,
            directives: :optional,
            sequence: :optional,
            timestamp: :required
    @type t() :: %Jido.BehaviorTree.Tick{
            agent: any() | nil,
            blackboard: any(),
            context: any(),
            directives: [any()],
            sequence: integer(),
            timestamp: any()
          }
  end

  public_api Jido.BehaviorTree.Tree do
    @spec depth(t()) :: non_neg_integer()
    @spec halt(t()) :: t()
    @spec new(Jido.BehaviorTree.Node.t()) :: t()
    @spec node_count(t()) :: non_neg_integer()
    @spec replace_root(t(), Jido.BehaviorTree.Node.t()) :: t()
    @spec root(t()) :: Jido.BehaviorTree.Node.t()
    @spec schema() :: Zoi.schema()
    @spec tick(t(), Jido.BehaviorTree.Tick.t()) :: {Jido.BehaviorTree.Status.t(), t()}
    @spec tick_with_context(t(), Jido.BehaviorTree.Tick.t()) ::
            {Jido.BehaviorTree.Status.t(), t(), Jido.BehaviorTree.Tick.t()}
    @spec traverse(t(), (Jido.BehaviorTree.Node.t() -> Jido.BehaviorTree.Node.t())) :: t()
    @spec valid?(t()) :: boolean()
    @spec validate(t()) :: :ok | {:error, Jido.Error.ValidationError.t()}
    @struct root: :required
    @type t() :: %Jido.BehaviorTree.Tree{root: any()}
  end
end
