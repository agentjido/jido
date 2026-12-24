# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.ErrorTest do
  use Plumbline.APICase, async: true

  public_api Jido.Error do
    @function config_error: 1
    @function execution_error: 1
    @function internal_error: 1
    @function routing_error: 1
    @function splode_error?: 2
    @function timeout_error: 1
    @function traverse_errors: 2
    @function unwrap!: 1
    @function unwrap!: 2
    @function validation_error: 1
    @function validation_result: 3
    @spec code(term()) :: code() | nil
    @spec config_error(String.t(), keyword() | map()) :: Jido.Error.ValidationError.t()
    @spec execution_error(String.t(), keyword() | map()) :: Jido.Error.ExecutionError.t()
    @spec internal_error(String.t(), keyword() | map()) :: Jido.Error.InternalError.t()
    @spec prefix_path(term(), list()) :: term()
    @spec prefix_result_path(term(), term()) :: term()
    @spec retryable?(term()) :: boolean()
    @spec routing_error(String.t(), keyword() | map()) :: Jido.Error.RoutingError.t()
    @spec sensitive_key?(term()) :: boolean()
    @spec stable_codes() :: [code()]
    @spec timeout_error(String.t(), keyword() | map()) :: Jido.Error.TimeoutError.t()
    @spec to_map(any()) :: projection()
    @spec type(term()) :: public_type()
    @spec validation_error(String.t(), keyword() | map()) :: Jido.Error.ValidationError.t()
    @spec validation_result(atom(), term(), String.t(), map()) ::
            {:error, Jido.Error.ValidationError.t()}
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
    @type class_module() ::
            Jido.Error.Execution
            | Jido.Error.Internal
            | Jido.Error.Invalid
            | Jido.Error.Routing
            | Jido.Error.Timeout
            | Splode.Error.Unknown
    @type code() ::
            :agent_callback_failed
            | :agent_exec_callback_failed
            | :agent_exec_callback_task_failed
            | :agent_exec_callback_timeout
            | :agent_exec_invalid_callback_result
            | :agent_invalid_callback_result
            | :agent_turn_timeout
            | :definition_mismatch
            | :invalid_checkpoint
            | :invalid_config
            | :invalid_env
            | :jido_instance_invalid_config
            | :jido_namespace_already_bound
            | :jido_namespace_mismatch
            | :jido_namespace_required
            | :missing_env
            | :non_portable_term
            | :persistence_callback_failed
            | :persistence_invalid_callback_result
            | :plugin_callback_failed
            | :plugin_callback_task_failed
            | :plugin_callback_timeout
            | :plugin_invalid_callback_result
            | :plugin_state_owner_violation
    @type error_class() :: :execution | :internal | :invalid | :routing | :timeout | :unknown
    @type projection() :: %{
            type: public_type(),
            message: String.t(),
            details: map(),
            retryable?: boolean()
          }
    @type public_type() ::
            :config_error
            | :execution_error
            | :internal
            | :invalid_action
            | :planning_error
            | :routing_error
            | :timeout
            | :validation_error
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

  public_api Jido.Error.ExecutionError do
    @function exception: 0
    @spec exception(opts :: Keyword.t()) :: %Jido.Error.ExecutionError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: term(),
            message: term(),
            path: term(),
            phase: term(),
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
            phase: :optional,
            splode: :optional,
            stacktrace: :optional,
            vars: :optional
    @type t() :: %Jido.Error.ExecutionError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: map(),
            message: String.t(),
            path: term(),
            phase: :execution | :planning | nil,
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
  end

  public_api Jido.Error.InternalError do
    @function exception: 0
    @spec exception(opts :: Keyword.t()) :: %Jido.Error.InternalError{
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
    @type t() :: %Jido.Error.InternalError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: map(),
            message: String.t(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
  end

  public_api Jido.Error.RoutingError do
    @function exception: 0
    @spec exception(opts :: Keyword.t()) :: %Jido.Error.RoutingError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: term(),
            message: term(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            target: term(),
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
            target: :optional,
            vars: :optional
    @type t() :: %Jido.Error.RoutingError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: map(),
            message: String.t(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            target: any(),
            vars: term()
          }
  end

  public_api Jido.Error.TimeoutError do
    @function exception: 0
    @spec exception(opts :: Keyword.t()) :: %Jido.Error.TimeoutError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: term(),
            message: term(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            timeout: term(),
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
            timeout: :optional,
            vars: :optional
    @type t() :: %Jido.Error.TimeoutError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: map(),
            message: String.t(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            timeout: nil | non_neg_integer(),
            vars: term()
          }
  end

  public_api Jido.Error.ValidationError do
    @function exception: 0
    @spec exception(opts :: Keyword.t()) :: %Jido.Error.ValidationError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            code: term(),
            details: term(),
            kind: term(),
            message: term(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            subject: term(),
            vars: term()
          }
    @struct __exception__: :optional,
            bread_crumbs: :optional,
            class: :optional,
            code: :optional,
            details: :optional,
            kind: :optional,
            message: :optional,
            path: :optional,
            splode: :optional,
            stacktrace: :optional,
            subject: :optional,
            vars: :optional
    @type t() :: %Jido.Error.ValidationError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            code: atom() | nil,
            details: map(),
            kind: :action | :config | :input | nil,
            message: String.t(),
            path: list() | nil,
            splode: term(),
            stacktrace: term(),
            subject: any(),
            vars: term()
          }
  end
end
