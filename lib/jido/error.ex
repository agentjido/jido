defmodule Jido.Error do
  @moduledoc """
  Unified error handling for the Jido ecosystem using Splode.

  ## Error Types

  Five error types cover all failure scenarios:

  | Error | Use Case |
  |-------|----------|
  | `ValidationError` | Invalid inputs, actions, and configs |
  | `ExecutionError` | Runtime failures during execution or planning |
  | `RoutingError` | Signal routing and dispatch failures |
  | `TimeoutError` | Operation timeouts |
  | `InternalError` | Unexpected system failures |

  ## Usage

      # Validation failures (with optional kind)
      Jido.Error.validation_error("Invalid email", kind: :input, subject: :email)
      Jido.Error.validation_error("Unknown action", kind: :action, subject: MyAction)

      # Execution failures (with optional phase)
      Jido.Error.execution_error("Action failed", phase: :run)
      Jido.Error.execution_error("Planning failed", phase: :planning)

      # Routing/dispatch failures
      Jido.Error.routing_error("No handler", target: "user.created")

      # Timeouts
      Jido.Error.timeout_error("Timed out", timeout: 5000)

      # Internal errors
      Jido.Error.internal_error("Unexpected failure")

  ## Splode Error Classes

  Errors are classified for aggregation (in order of precedence):
  - `:invalid` - Validation failures
  - `:execution` - Runtime failures
  - `:routing` - Routing/dispatch failures
  - `:timeout` - Timeouts
  - `:internal` - Unexpected failures

  ## Stable Program Codes

  Jido-owned conversions store a stable atom in `error.details.code` (or
  `error.code` for `ValidationError`). Use `code/1` to read a registered
  cross-domain code. Do not use a human-readable message as a program key.
  `stable_codes/0` returns the closed cross-domain registry for this release;
  domain-local codes (such as `Jido.Joi`, `Jido.Codec`, `Jido.Expr`, and
  `Jido.Signal.Catalog` codes) remain owned by their components and are
  preserved in `to_map/1` details.
  """

  # Splode error classes (internal - do not use directly)

  defmodule Invalid do
    @moduledoc false
    use Splode.ErrorClass, class: :invalid
  end

  defmodule Execution do
    @moduledoc false
    use Splode.ErrorClass, class: :execution
  end

  defmodule Routing do
    @moduledoc false
    use Splode.ErrorClass, class: :routing
  end

  defmodule Timeout do
    @moduledoc false
    use Splode.ErrorClass, class: :timeout
  end

  defmodule Internal do
    @moduledoc false
    use Splode.ErrorClass, class: :internal

    defmodule UnknownError do
      @moduledoc false
      use Splode.Error, class: :internal, fields: [:message, :details, :error]

      @impl true
      def exception(opts) do
        opts = if is_map(opts), do: Map.to_list(opts), else: opts

        message =
          opts
          |> Keyword.get(:message)
          |> Kernel.||(unknown_message(opts[:error]))

        opts
        |> Keyword.put(:message, message)
        |> Keyword.put_new(:details, %{})
        |> Keyword.update!(:details, &Jido.Error.normalize_details/1)
        |> super()
      end

      defp unknown_message(error) when is_binary(error), do: error
      defp unknown_message(nil), do: "Unknown error"
      defp unknown_message(error), do: Jido.Error.to_map(error).message
    end
  end

  use Splode,
    error_classes: [
      invalid: Invalid,
      execution: Execution,
      routing: Routing,
      timeout: Timeout,
      internal: Internal
    ],
    unknown_error: Internal.UnknownError

  @typedoc """
  A stable Jido-owned program code.

  The code is stored in `error.details.code`. Call `code/1` instead of matching
  a human-readable message. Codes from adjacent packages remain owned by those
  packages.
  """
  @type code ::
          :non_portable_term
          | :invalid_checkpoint
          | :definition_mismatch
          | :agent_invalid_callback_result
          | :agent_callback_failed
          | :plugin_state_owner_violation
          | :plugin_invalid_callback_result
          | :plugin_callback_failed
          | :plugin_callback_timeout
          | :plugin_callback_task_failed
          | :persistence_invalid_callback_result
          | :persistence_callback_failed
          | :agent_exec_invalid_callback_result
          | :agent_exec_callback_failed
          | :agent_exec_callback_timeout
          | :agent_exec_callback_task_failed
          | :agent_turn_timeout
          | :missing_env
          | :invalid_env
          | :invalid_config
          | :jido_instance_invalid_config
          | :jido_namespace_already_bound
          | :jido_namespace_required
          | :jido_namespace_mismatch

  @typedoc "The normalized type in a version-1 public error projection."
  @type public_type ::
          :validation_error
          | :invalid_action
          | :config_error
          | :planning_error
          | :execution_error
          | :routing_error
          | :timeout
          | :internal

  @typedoc "The exact version-1 public error projection."
  @type projection :: %{
          required(:type) => public_type(),
          required(:message) => String.t(),
          required(:details) => map(),
          required(:retryable?) => boolean()
        }

  @stable_codes [
    :non_portable_term,
    :invalid_checkpoint,
    :definition_mismatch,
    :agent_invalid_callback_result,
    :agent_callback_failed,
    :plugin_state_owner_violation,
    :plugin_invalid_callback_result,
    :plugin_callback_failed,
    :plugin_callback_timeout,
    :plugin_callback_task_failed,
    :persistence_invalid_callback_result,
    :persistence_callback_failed,
    :agent_exec_invalid_callback_result,
    :agent_exec_callback_failed,
    :agent_exec_callback_timeout,
    :agent_exec_callback_task_failed,
    :agent_turn_timeout,
    :missing_env,
    :invalid_env,
    :invalid_config,
    :jido_instance_invalid_config,
    :jido_namespace_already_bound,
    :jido_namespace_required,
    :jido_namespace_mismatch
  ]

  @validation_kinds [:input, :action, :config]

  # ============================================================================
  # Error Structs
  # ============================================================================

  defmodule ValidationError do
    @moduledoc """
    Error for validation failures.

    Covers invalid inputs, actions, and configurations.

    ## Fields

    - `message` - Human-readable error message
    - `kind` - Category: `:input`, `:action`, `:config`
    - `subject` - The invalid value (field name, action module, etc.)
    - `details` - Additional context
    """
    use Splode.Error,
      class: :invalid,
      fields: [:message, :kind, :subject, :code, :details]

    @type t :: %__MODULE__{
            message: String.t(),
            kind: :input | :action | :config | nil,
            subject: any(),
            code: atom() | nil,
            path: list() | nil,
            details: map()
          }

    @impl true
    def exception(opts) do
      opts = if is_map(opts), do: Map.to_list(opts), else: opts

      opts
      |> Keyword.put_new(:message, "Validation failed")
      |> Keyword.put_new(:details, %{})
      |> Keyword.update!(:details, &Jido.Error.normalize_details/1)
      |> super()
    end
  end

  defmodule ExecutionError do
    @moduledoc """
    Error for runtime execution failures.

    Covers action execution and planning failures.

    ## Fields

    - `message` - Human-readable error message
    - `phase` - Where failure occurred: `:execution`, `:planning`
    - `details` - Additional context
    """
    use Splode.Error,
      class: :execution,
      fields: [:message, :phase, :details]

    @type t :: %__MODULE__{
            message: String.t(),
            phase: :execution | :planning | nil,
            details: map()
          }

    @impl true
    def exception(opts) do
      opts = if is_map(opts), do: Map.to_list(opts), else: opts

      opts
      |> Keyword.put_new(:message, "Execution failed")
      |> Keyword.put_new(:phase, :execution)
      |> Keyword.put_new(:details, %{})
      |> Keyword.update!(:details, &Jido.Error.normalize_details/1)
      |> super()
    end
  end

  defmodule RoutingError do
    @moduledoc """
    Error for signal routing and dispatch failures.

    Agent command preparation uses this public type for missing routes and
    invalid Signal types. This applies to direct Agent commands and live Agent
    Server calls. When several targets match, Jido uses the first target in
    Router order. A wrapped Signal Router error retains its details and retry
    hints, with the original error stored in `details.cause`.

    ## Fields

    - `message` - Human-readable error message
    - `target` - The intended routing target
    - `details` - Additional context
    """
    use Splode.Error,
      class: :routing,
      fields: [:message, :target, :details]

    @type t :: %__MODULE__{
            message: String.t(),
            target: any(),
            details: map()
          }

    @impl true
    def exception(opts) do
      opts = if is_map(opts), do: Map.to_list(opts), else: opts

      opts
      |> Keyword.put_new(:message, "Routing failed")
      |> Keyword.put_new(:details, %{})
      |> Keyword.update!(:details, &Jido.Error.normalize_details/1)
      |> super()
    end
  end

  defmodule TimeoutError do
    @moduledoc """
    Error for operation timeouts.

    ## Fields

    - `message` - Human-readable error message
    - `timeout` - The timeout value in milliseconds
    - `details` - Additional context
    """
    use Splode.Error,
      class: :timeout,
      fields: [:message, :timeout, :details]

    @type t :: %__MODULE__{
            message: String.t(),
            timeout: non_neg_integer() | nil,
            details: map()
          }

    @impl true
    def exception(opts) do
      opts = if is_map(opts), do: Map.to_list(opts), else: opts

      opts
      |> Keyword.put_new(:message, "Operation timed out")
      |> Keyword.put_new(:details, %{})
      |> Keyword.update!(:details, &Jido.Error.normalize_details/1)
      |> super()
    end
  end

  defmodule InternalError do
    @moduledoc """
    Error for unexpected internal failures.

    ## Fields

    - `message` - Human-readable error message
    - `details` - Additional context
    """
    use Splode.Error, class: :internal, fields: [:message, :details]

    @type t :: %__MODULE__{
            message: String.t(),
            details: map()
          }

    @impl true
    def exception(opts) do
      opts = if is_map(opts), do: Map.to_list(opts), else: opts

      opts
      |> Keyword.put_new(:message, "Internal error")
      |> Keyword.put_new(:details, %{})
      |> Keyword.update!(:details, &Jido.Error.normalize_details/1)
      |> super()
    end
  end

  # ============================================================================
  # Error Constructors
  # ============================================================================

  @doc false
  @spec normalize_details(term()) :: map()
  def normalize_details(details) when is_map(details), do: details
  def normalize_details(_details), do: %{}

  @doc "Prefixes a structured error path. A missing or malformed existing path uses the prefix."
  @spec prefix_path(term(), list()) :: term()
  def prefix_path(%ValidationError{details: details} = error, path)
      when is_map(details) and is_list(path) and is_integer(length(path)) do
    prefixed = path ++ existing_validation_path(error)
    %{error | path: prefixed, details: Map.put(details, :path, prefixed)}
  end

  def prefix_path(%{details: details} = error, path)
      when is_map(details) and is_list(path) and is_integer(length(path)) do
    existing = Map.get(details, :path)
    path = if proper_list?(existing), do: path ++ existing, else: path
    %{error | details: Map.put(details, :path, path)}
  end

  def prefix_path(error, _path), do: error

  @doc "Creates a validation error result with a stable code and field path."
  @spec validation_result(atom(), term(), String.t(), map()) :: {:error, ValidationError.t()}
  def validation_result(code, path, message, details \\ %{}) when is_atom(code) do
    {:error,
     struct!(ValidationError,
       message: message,
       code: code,
       path: normalize_validation_path(path),
       details: normalize_details(details)
     )}
  end

  @doc "Prefixes the field path in a validation error result."
  @spec prefix_result_path(term(), term()) :: term()
  def prefix_result_path({:error, %ValidationError{} = error}, path) do
    prefixed = normalize_validation_path(path) ++ existing_validation_path(error)

    details =
      if is_map(error.details) and Map.has_key?(error.details, :path),
        do: Map.put(error.details, :path, prefixed),
        else: error.details

    {:error, %{error | path: prefixed, details: details}}
  end

  def prefix_result_path(result, _path), do: result

  @doc """
  Creates a validation error.

  ## Options

  - `:kind` - Category: `:input`, `:action`, `:config`
  - `:subject` - The invalid value
  - `:details` - Additional context map

  ## Examples

      validation_error("Invalid email", kind: :input, subject: :email)
      validation_error("Unknown action", kind: :action, subject: MyAction)
  """
  @spec validation_error(String.t(), keyword() | map()) :: ValidationError.t()
  def validation_error(message, opts \\ []) do
    opts = if is_map(opts), do: Map.to_list(opts), else: opts
    explicit_kind = opts[:kind]

    kind = if explicit_kind in @validation_kinds, do: explicit_kind
    subject = opts[:subject]
    reserved_keys = if kind, do: [:kind, :subject], else: [:subject]
    details = merge_extra_details(opts, reserved_keys)

    ValidationError.exception(
      message: message,
      kind: kind,
      subject: subject,
      code: validation_code(details),
      path: validation_path(details),
      details: details
    )
  end

  @doc "Creates a configuration validation error."
  @spec config_error(String.t(), keyword() | map()) :: ValidationError.t()
  def config_error(message, details \\ %{}) do
    validation_error(message, kind: :config, details: normalize_constructor_details(details))
  end

  @doc """
  Creates an execution error.

  ## Options

  - `:phase` - Where failure occurred: `:execution`, `:planning`
  - `:details` - Additional context map
  - Any other keys are merged into `details`
  """
  @spec execution_error(String.t(), keyword() | map()) :: ExecutionError.t()
  def execution_error(message, opts \\ []) do
    opts = if is_map(opts), do: Map.to_list(opts), else: opts
    details = merge_extra_details(opts, [:phase])

    ExecutionError.exception(
      message: message,
      phase: Keyword.get(opts, :phase, :execution),
      details: details
    )
  end

  @doc """
  Creates a routing error.

  ## Options

  - `:target` - The intended routing target
  - `:details` - Additional context map
  """
  @spec routing_error(String.t(), keyword() | map()) :: RoutingError.t()
  def routing_error(message, opts \\ []) do
    opts = if is_map(opts), do: Map.to_list(opts), else: opts

    RoutingError.exception(
      message: message,
      target: Keyword.get(opts, :target),
      details: merge_extra_details(opts, [:target])
    )
  end

  @doc """
  Creates a timeout error.

  ## Options

  - `:timeout` - The timeout value in milliseconds
  - `:details` - Additional context map
  """
  @spec timeout_error(String.t(), keyword() | map()) :: TimeoutError.t()
  def timeout_error(message, opts \\ []) do
    opts = if is_map(opts), do: Map.to_list(opts), else: opts

    TimeoutError.exception(
      message: message,
      timeout: Keyword.get(opts, :timeout),
      details: merge_extra_details(opts, [:timeout])
    )
  end

  @doc """
  Creates an internal error.

  ## Options

  - `:details` - Additional context map
  """
  @spec internal_error(String.t(), keyword() | map()) :: InternalError.t()
  def internal_error(message, opts \\ []) do
    opts = if is_map(opts), do: Map.to_list(opts), else: opts

    InternalError.exception(
      message: message,
      details: merge_extra_details(opts, [])
    )
  end

  defp merge_extra_details(opts, reserved_keys) do
    explicit_details = opts |> Keyword.get(:details, %{}) |> normalize_details()

    extra_details =
      opts
      |> Keyword.drop([:details | reserved_keys])
      |> Map.new()

    Map.merge(extra_details, explicit_details)
  end

  defp normalize_constructor_details(details) when is_map(details), do: details

  defp normalize_constructor_details(details) when is_list(details) do
    if Keyword.keyword?(details), do: Map.new(details), else: %{}
  end

  defp normalize_constructor_details(_details), do: %{}

  defp validation_code(%{code: code}) when is_atom(code) and not is_nil(code), do: code
  defp validation_code(_details), do: nil

  defp validation_path(%{path: path}), do: if(proper_list?(path), do: path, else: [])
  defp validation_path(_details), do: []

  defp existing_validation_path(%ValidationError{path: path, details: details}) do
    cond do
      proper_list?(path) and path != [] -> path
      is_map(details) and proper_list?(Map.get(details, :path)) -> Map.get(details, :path)
      true -> []
    end
  end

  defp normalize_validation_path(path) when is_list(path),
    do: if(proper_list?(path), do: path, else: [])

  defp normalize_validation_path(nil), do: []
  defp normalize_validation_path(segment), do: [segment]

  defp proper_list?(value), do: is_list(value) and not List.improper?(value)

  # ============================================================================
  # Utilities
  # ============================================================================

  @doc "Returns the stable public type for an error."
  @spec type(term()) :: public_type()
  def type(error), do: unified_type(error)

  @doc """
  Returns the registered Jido program code carried by an error.

  Only codes in `stable_codes/0` are returned. Domain-local validation codes
  remain on the error's `code`/`details` fields and in `to_map/1` details.
  """
  @spec code(term()) :: code() | nil
  def code({:error, reason, _effects}), do: code(reason)
  def code({:error, reason}), do: code(reason)
  def code(%{details: %{code: code}}) when code in @stable_codes, do: code
  def code(%{code: code}) when code in @stable_codes, do: code
  def code(_error), do: nil

  @doc "Returns the closed set of cross-domain Jido-owned program codes."
  @spec stable_codes() :: [code()]
  def stable_codes, do: @stable_codes

  @transport_max_depth 4
  @transport_max_causes 2
  @transport_max_items 20
  @transport_max_string 512
  @known_error_type_strings %{
    "validation_error" => :validation_error,
    "invalid_action" => :invalid_action,
    "config_error" => :config_error,
    "planning_error" => :planning_error,
    "execution_error" => :execution_error,
    "routing_error" => :routing_error,
    "timeout" => :timeout
  }
  @redacted "[REDACTED]"
  @unavailable_message "[EXCEPTION MESSAGE UNAVAILABLE]"
  @omitted "[OMITTED]"
  @depth_limit "[DEPTH_LIMIT]"
  @sensitive_key_fragments ~w[
    apikey
    authorization
    cookie
    credential
    credentials
    passphrase
    password
    privatekey
    query
    secret
    signature
    token
  ]

  @doc """
  Returns whether a map or keyword key is treated as sensitive for public redaction.

  Keys are normalized by stripping non-alphanumeric separators and comparing
  case-insensitively against the shared sensitive-key fragment list.
  """
  @spec sensitive_key?(term()) :: boolean()
  def sensitive_key?(key) when is_atom(key) or is_binary(key) do
    key |> sanitize_key() |> compact_key() |> sensitive_compact_key?()
  end

  def sensitive_key?(_key), do: false

  @doc """
  Converts an error into a stable, public map.

  The returned map is suitable for transport and reporting boundaries. It
  includes bounded, sanitized details and never includes stacktraces by default.

  Details traverse at most #{@transport_max_depth} container levels, with up to
  #{@transport_max_items} entries per map or list. Scalar leaves are kept at the
  depth limit, so validation paths retain field names and list indexes. Strings
  are limited to #{@transport_max_string} characters plus a truncation suffix.
  Nested error groups include at most #{@transport_max_causes} causes.
  Invalid UTF-8 binaries use bounded inspection.
  Improper lists use `[IMPROPER LIST]` without inspecting their sensitive data.
  Deeper containers and opaque terms are replaced with `#{@depth_limit}`.
  """
  @spec to_map(any()) :: projection()
  def to_map(error), do: project(error, @transport_max_causes)

  defp project(error, remaining_causes) do
    %{
      type: unified_type(error),
      message: public_message(error),
      details: public_details(error, remaining_causes),
      retryable?: retryable?(error)
    }
  end

  @doc """
  Returns whether an error is safe to retry by default.

  Explicit `:retry`, `:retryable`, and `:retryable?` boolean hints in structured
  details override the default classification. Nested hint lookup uses the
  public transport depth limit.
  """
  @spec retryable?(term()) :: boolean()
  def retryable?({:error, reason, _effects}), do: retryable?(reason)
  def retryable?({:error, reason}), do: retryable?(reason)
  def retryable?(%{} = error), do: retryable_hint(error, default_retryable?(error))
  def retryable?(reason), do: default_retryable?(reason)

  defp public_message(error) when is_exception(error), do: safe_exception_message(error)

  defp public_message(%{message: message}), do: transport_string(message)
  defp public_message(%{"message" => message}), do: transport_string(message)
  defp public_message(error), do: error |> sanitize_transport() |> safe_inspect()

  defp public_details(%ValidationError{} = error, _remaining_causes) do
    error.details
    |> sanitize_details()
    |> merge_public_fields(%{
      kind: error.kind,
      subject: error.subject,
      code: error.code,
      path: non_empty_path(error.path)
    })
  end

  defp public_details(%ExecutionError{} = error, _remaining_causes) do
    error.details
    |> sanitize_details()
    |> merge_public_fields(%{phase: error.phase})
  end

  defp public_details(%RoutingError{} = error, _remaining_causes) do
    error.details
    |> sanitize_details()
    |> merge_public_fields(%{target: error.target})
  end

  defp public_details(%TimeoutError{} = error, _remaining_causes) do
    error.details
    |> sanitize_details()
    |> merge_public_fields(%{timeout: error.timeout})
  end

  defp public_details(%Jido.Joi.ParseError{errors: errors}, _remaining_causes)
       when is_list(errors) do
    %{errors: project_group(errors, &project_joi_issue/1)}
  end

  defp public_details(%struct{errors: errors}, remaining_causes)
       when struct in [Invalid, Execution, Routing, Timeout, Internal] and is_list(errors) do
    %{errors: project_group(errors, &maybe_error_map(&1, remaining_causes))}
  end

  defp public_details(%Jido.Expr.Error{} = error, _remaining_causes) do
    error.details
    |> sanitize_details()
    |> merge_public_fields(%{
      reason: error.reason,
      operator: error.operator,
      path: non_empty_path(error.path)
    })
  end

  defp public_details(%Jido.Codec.Document.Error{} = error, _remaining_causes) do
    error.details
    |> sanitize_details()
    |> merge_public_fields(%{reason: error.reason, path: non_empty_path(error.path)})
  end

  defp public_details(%{details: details}, _remaining_causes), do: sanitize_details(details)
  defp public_details(%{"details" => details}, _remaining_causes), do: sanitize_details(details)
  defp public_details(_error, _remaining_causes), do: %{}

  defp non_empty_path(path) when path in [nil, []], do: nil
  defp non_empty_path(path), do: path

  defp project_joi_issue(%{code: code, path: path, message: message}) do
    %{
      code: sanitize_transport(code, @transport_max_depth - 1),
      path: sanitize_transport(path, @transport_max_depth - 1),
      message: transport_string(message)
    }
  end

  defp project_joi_issue(issue), do: sanitize_transport(issue, @transport_max_depth - 1)

  defp maybe_error_map(nil, _remaining_causes), do: nil
  defp maybe_error_map(_error, 0), do: @depth_limit
  defp maybe_error_map(error, remaining_causes), do: project(error, remaining_causes - 1)

  defp sanitize_details(details) when is_map(details), do: sanitize_transport(details)
  defp sanitize_details(details) when details in [nil, []], do: %{}
  defp sanitize_details(details), do: %{value: sanitize_transport(details)}

  defp merge_public_fields(details, fields) do
    fields
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new(fn {key, value} -> {key, sanitize_transport(value)} end)
    |> then(&Map.merge(details, &1))
  end

  defp sanitize_transport(value, depth \\ @transport_max_depth)

  defp sanitize_transport(value, _depth) when is_binary(value) do
    if String.valid?(value), do: truncate_string(value), else: safe_inspect(value)
  end

  defp sanitize_transport(value, _depth)
       when is_boolean(value) or is_number(value) or is_atom(value),
       do: value

  defp sanitize_transport(_value, 0), do: @depth_limit

  defp sanitize_transport(%_{} = value, _depth) when is_exception(value) do
    %{
      type: value.__struct__ |> Module.split() |> Enum.join("."),
      message: safe_exception_message(value)
    }
  end

  defp sanitize_transport(%_{} = value, depth) do
    value
    |> Map.from_struct()
    |> Map.put(:struct, value.__struct__)
    |> sanitize_transport(depth)
  rescue
    _ -> safe_inspect(value)
  end

  defp sanitize_transport(value, depth) when is_map(value) do
    sanitize_key_value_pairs(value, depth)
  end

  defp sanitize_transport(value, depth) when is_list(value) do
    case transport_list_kind(value) do
      :key_value ->
        sanitize_key_value_pairs(value, depth)

      :list ->
        value
        |> Enum.take(@transport_max_items)
        |> Enum.map(&sanitize_transport(&1, depth - 1))

      :improper ->
        "[IMPROPER LIST]"
    end
  end

  defp sanitize_transport({key, value}, depth) when is_atom(key) or is_binary(key) do
    [entry] = Map.to_list(sanitize_key_value_pairs([{key, value}], depth))
    safe_inspect(entry)
  end

  defp sanitize_transport(value, depth) when is_tuple(value) do
    value
    |> Tuple.to_list()
    |> Enum.take(@transport_max_items)
    |> Enum.map(&sanitize_transport(&1, depth - 1))
    |> List.to_tuple()
    |> safe_inspect()
  end

  defp sanitize_transport(value, _depth), do: safe_inspect(value)

  defp sanitize_key(key) when is_atom(key), do: key
  defp sanitize_key(key) when is_binary(key), do: sanitize_utf8(key)
  defp sanitize_key(key) when is_number(key), do: to_string(key)

  defp sanitize_key(key) do
    case safe_inspect(key) do
      "#Inspect.Error" -> "#Inspect.Error"
      _inspected -> "[COMPLEX_KEY]"
    end
  end

  defp sanitize_key_value_pairs(entries, depth) do
    entries
    |> Enum.take(@transport_max_items)
    |> Map.new(fn {key, nested_value} ->
      sanitized_key = sanitize_key(key)
      compact_key = compact_key(sanitized_key)

      nested_value =
        cond do
          sensitive_compact_key?(compact_key) -> @redacted
          String.contains?(compact_key, "stacktrace") -> @omitted
          true -> sanitize_transport(nested_value, depth - 1)
        end

      public_key =
        if is_binary(sanitized_key), do: truncate_string(sanitized_key), else: sanitized_key

      {public_key, nested_value}
    end)
  end

  # Classify the full shape before using Enum. Do not inspect an improper tail:
  # it can contain sensitive details that would bypass key-based redaction.
  defp transport_list_kind([]), do: :list
  defp transport_list_kind(value), do: transport_list_kind(value, :key_value)

  defp transport_list_kind([], kind), do: kind

  defp transport_list_kind([{_key, _value} | tail], :key_value),
    do: transport_list_kind(tail, :key_value)

  defp transport_list_kind([_head | tail], _kind), do: transport_list_kind(tail, :list)
  defp transport_list_kind(_tail, _kind), do: :improper

  defp compact_key(key), do: key |> to_string() |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "")

  defp sensitive_compact_key?(compact_key) do
    Enum.any?(@sensitive_key_fragments, &String.contains?(compact_key, &1))
  end

  defp transport_string(value), do: transport_string(value, @transport_max_depth)

  defp transport_string(value, _depth) when is_binary(value), do: truncate_string(value)
  defp transport_string(%{message: _message}, 0), do: @depth_limit
  defp transport_string(%{"message" => _message}, 0), do: @depth_limit
  defp transport_string(%{message: message}, depth), do: transport_string(message, depth - 1)
  defp transport_string(%{"message" => message}, depth), do: transport_string(message, depth - 1)
  defp transport_string(value, _depth), do: value |> sanitize_transport() |> safe_inspect()

  defp safe_exception_message(error, depth \\ @transport_max_causes)
  defp safe_exception_message(_error, 0), do: @depth_limit

  defp safe_exception_message(%{class: _class, errors: errors} = error, depth)
       when is_exception(error) and is_list(errors) do
    errors
    |> project_group(&safe_exception_message(&1, depth - 1))
    |> case do
      messages when is_list(messages) -> messages |> Enum.join("; ") |> truncate_string()
      fallback -> fallback
    end
  end

  defp safe_exception_message(%module{} = error, _depth) when is_exception(error) do
    case module.message(error) do
      message when is_binary(message) -> truncate_string(message)
      _other -> @unavailable_message
    end
  rescue
    _error -> @unavailable_message
  catch
    _kind, _reason -> @unavailable_message
  end

  defp safe_exception_message(value, _depth), do: value |> sanitize_transport() |> safe_inspect()

  defp project_group(errors, project) do
    case group_prefix(errors, @transport_max_items, []) do
      items when is_list(items) -> Enum.map(items, project)
      fallback -> fallback
    end
  end

  defp group_prefix(_errors, 0, acc), do: Enum.reverse(acc)
  defp group_prefix([], _remaining, acc), do: Enum.reverse(acc)

  defp group_prefix([error | rest], remaining, acc),
    do: group_prefix(rest, remaining - 1, [error | acc])

  defp group_prefix(_tail, _remaining, _acc), do: "[IMPROPER LIST]"

  defp sanitize_utf8(value), do: String.replace_invalid(value)

  defp safe_inspect(value) do
    inspected =
      inspect(value, limit: @transport_max_items, printable_limit: @transport_max_string)

    if String.starts_with?(inspected, "#Inspect.Error<"),
      do: "#Inspect.Error",
      else: truncate_string(inspected)
  catch
    _kind, _reason -> "#Inspect.Error"
  end

  defp truncate_string(value, max_chars \\ @transport_max_string) do
    value = sanitize_utf8(value)

    if String.length(value) > max_chars do
      String.slice(value, 0, max_chars) <> "...(truncated)"
    else
      value
    end
  end

  defp retryable_hint(term, default) do
    case extract_retry_hint(term, @transport_max_depth) do
      value when is_boolean(value) -> value
      _ -> default
    end
  end

  defp extract_retry_hint(_term, 0), do: nil

  defp extract_retry_hint(%{} = map, depth) do
    cond do
      is_boolean(Map.get(map, :retry)) -> Map.get(map, :retry)
      is_boolean(Map.get(map, "retry")) -> Map.get(map, "retry")
      is_boolean(Map.get(map, :retryable)) -> Map.get(map, :retryable)
      is_boolean(Map.get(map, "retryable")) -> Map.get(map, "retryable")
      is_boolean(Map.get(map, :retryable?)) -> Map.get(map, :retryable?)
      is_boolean(Map.get(map, "retryable?")) -> Map.get(map, "retryable?")
      Map.has_key?(map, :details) -> extract_retry_hint(Map.get(map, :details), depth - 1)
      Map.has_key?(map, "details") -> extract_retry_hint(Map.get(map, "details"), depth - 1)
      Map.has_key?(map, :reason) -> extract_retry_hint(Map.get(map, :reason), depth - 1)
      Map.has_key?(map, "reason") -> extract_retry_hint(Map.get(map, "reason"), depth - 1)
      true -> nil
    end
  end

  defp extract_retry_hint(keyword, _depth) do
    if Keyword.keyword?(keyword) do
      cond do
        is_boolean(Keyword.get(keyword, :retry)) -> Keyword.get(keyword, :retry)
        is_boolean(Keyword.get(keyword, :retryable)) -> Keyword.get(keyword, :retryable)
        is_boolean(Keyword.get(keyword, :retryable?)) -> Keyword.get(keyword, :retryable?)
        true -> nil
      end
    end
  end

  defp default_retryable?(type) when is_atom(type), do: default_retryable_for_type?(type)
  defp default_retryable?(error), do: error |> unified_type() |> default_retryable_for_type?()

  defp default_retryable_for_type?(type)
       when type in [:validation_error, :invalid_action, :config_error],
       do: false

  defp default_retryable_for_type?(_type), do: true

  # Maps error structs to unified type atoms
  defp unified_type(%ValidationError{code: :unmatched_input}), do: :routing_error
  defp unified_type(%ValidationError{kind: :action}), do: :invalid_action
  defp unified_type(%ValidationError{kind: :config}), do: :config_error
  defp unified_type(%ValidationError{}), do: :validation_error
  defp unified_type(%ExecutionError{phase: :planning}), do: :planning_error
  defp unified_type(%ExecutionError{}), do: :execution_error
  defp unified_type(%RoutingError{}), do: :routing_error
  defp unified_type(%TimeoutError{}), do: :timeout
  defp unified_type(%InternalError{}), do: :internal
  defp unified_type(%Internal.UnknownError{}), do: :internal
  defp unified_type(%Jido.Joi.ParseError{}), do: :validation_error
  defp unified_type(%Jido.Expr.Error{}), do: :validation_error

  defp unified_type(%{code: :unmatched_input, path: path}) when is_list(path),
    do: :routing_error

  defp unified_type(%{class: :internal}), do: :internal

  defp unified_type(%{code: code, path: path}) when is_atom(code) and is_list(path),
    do: :validation_error

  defp unified_type(%{class: :execution, timeout: _timeout}), do: :timeout
  defp unified_type(%{class: :invalid}), do: :validation_error
  defp unified_type(%{class: :config}), do: :config_error
  defp unified_type(%{class: :execution}), do: :execution_error
  defp unified_type(%{class: :routing}), do: :routing_error
  defp unified_type(%{class: :timeout}), do: :timeout

  defp unified_type(%{type: type}) when is_atom(type), do: unified_type_from_atom(type)
  defp unified_type(%{type: type}) when is_binary(type), do: unified_type_from_string(type)
  defp unified_type(%{"type" => type}) when is_atom(type), do: unified_type_from_atom(type)
  defp unified_type(%{"type" => type}) when is_binary(type), do: unified_type_from_string(type)

  defp unified_type(_), do: :internal

  defp unified_type_from_string(type) do
    Map.get(@known_error_type_strings, normalize_type_string(type), :internal)
  end

  defp unified_type_from_atom(type), do: type |> Atom.to_string() |> unified_type_from_string()

  defp normalize_type_string(type) do
    type
    |> String.trim()
    |> String.trim_leading(":")
    |> String.downcase()
  end
end
