defmodule Jido.Plugin do
  @moduledoc """
  Defines one reusable Plugin through optional callbacks.

      defmodule MyApp.Counter do
        alias Jido.Joi

        use Jido.Plugin

        @impl true
        def state_spec(_opts), do: {:turns, Joi.integer() |> Joi.default(0)}

        @impl true
        def reduce(reduction, _opts), do: {:ok, reduction.plugin_state + 1}
      end

  Implement only the documented callbacks that the Plugin needs. Jido selects
  capabilities from these callbacks at compile time. No roles or separate facet
  modules are required. A large Plugin can delegate work to ordinary modules.

  Core keeps callback ownership and execution order. Agent callbacks prepare
  portable input, optionally select one declared matching route, and reduce one
  owned field in the complete Agent state.
  Agent Server callbacks admit live input, manage a supervised runtime, and
  run work after commit. Persistence callbacks convert the owned state value.

  Configure a Plugin with `plugins: [{MyApp.Counter, %{}}]`.
  Map definitions store the same data once in the `plugins` contribution list.
  A Plugin can add Spark sections and imports. Set `id`
  to give the provider a stable name and `vsn` to set its version (default 1).
  Provider callbacks are authoring callbacks. They are not runtime callbacks
  in this Plugin behavior.
  Runtime callbacks receive config as keyword options. The optional `option_keys`
  mapping can restrict those options by owner.

  A reducer requires `state_spec/1`. Persistence requires an owned state field
  and both `dump/3` and `load/3`. Runtime dispatch requires owned Directives.
  Jido validates these contracts when it normalizes the declaration.

  Prepared and live inputs remain separate:
  `context.plugin_inputs[MyApp.Counter].prepared` and
  `context.plugin_inputs[MyApp.Counter].runtime`.
  `after_commit/3` is a required step before Directive dispatch when defined.

  Follow [Write a Stateful Plugin](write-a-stateful-plugin.html) to define and
  run a Plugin. Use [Test Plugins](testing-plugins.html) to check its callbacks,
  direct Agent commands, and live behavior.
  """

  alias Jido.{Error, Joi}
  alias Jido.Plugin.Init

  @type declaration :: module() | {module(), map()}
  @type state_spec :: :none | {atom(), Joi.schema()}

  @doc """
  Prepares one portable input value before route selection.

  Return `{:ok, value}` to supply `context.plugin_inputs[plugin].prepared` to
  the handler. Return `{:error, reason}` to fail the Turn. The callback runs
  during direct and live Agent commands.
  """
  @callback prepare(Jido.Agent.Plugin.Preparation.t(), keyword()) :: {:ok, term()} | {:error, term()}

  @callback select_route(Jido.Agent.Plugin.RouteSelection.t(), keyword()) ::
              :default | {:ok, atom()} | {:error, term()}

  @doc """
  Declares one owned state field and its Joi schema, or returns `:none`.

  Return `{:error, reason}` to reject the declaration. When the second element
  is a Joi schema, the tuple declares a field with the key `:error`.
  """
  @callback state_spec(keyword()) :: state_spec() | {:error, term()}

  @doc """
  Builds the initial value of a missing owned field when an Agent is created.

  Runs after the Agent's initialize/2 callback and before Joi checks the full
  state. Explicit state, validation and checkpoint recovery skip this callback.
  Use a static Joi default when each instance can share the same value.
  """
  @callback init_state(keyword()) :: {:ok, term()} | {:error, term()}

  @callback directives(keyword()) :: [module()] | {:error, term()}

  @doc """
  Calculates the next value of the field declared by `c:state_spec/1`.

  Receives the state before the Turn, the current candidate state, the
  prepared input, and validated Directives. Return `{:ok, value}` to update
  the owned field. Jido validates the value against the field schema.
  Return `{:error, reason}` to fail the Turn.
  """
  @callback reduce(Jido.Agent.Plugin.Reduction.t(), keyword()) :: {:ok, term()} | {:error, term()}

  @doc """
  Prepares parameters for the selected Action or Flow route.

  Receives the selected route, the original request map, the parameters
  with route defaults applied, and the Plugin options. Return
  `{:ok, params}` to pass a parameter map to normal executable validation.
  The callback runs during direct and live Agent commands in Plugin
  declaration order. The Signal, target, state, and caller context stay
  outside this callback's control.
  """
  @callback prepare_route_input(map(), map(), map(), keyword()) :: {:ok, map()} | {:error, term()}
  @callback validate_options(keyword()) :: :ok | {:error, term()}

  @doc """
  Returns input for the Turn. Durable continuations retain portable input.
  To keep a live value out of storage, return `{:ok, input, {:revalidate, token}}`
  with a portable, non-nil version. Recovery repeats admission. A changed
  token fails the Turn before execution.
  """
  @callback admit(term() | nil, Jido.Plugin.Context.Admission.t(), keyword()) ::
              {:ok, term()} | {:ok, term(), {:revalidate, term()}} | {:error, term()}
  @callback prepare_outbound(
              term() | nil,
              Jido.Signal.t(),
              Jido.Plugin.Context.signal_t(),
              keyword()
            ) ::
              {:ok, Jido.Signal.t()} | {:error, term()}
  @callback dispatch(term() | nil, struct(), Jido.Plugin.Context.directive_t(), keyword()) ::
              :ok | {:error, term()}
  @callback child_spec(Init.t()) :: Supervisor.child_spec()
  @doc "Checks readiness of the runtime root declared by `child_spec/1`."
  @callback await_ready(term(), keyword()) :: :ok | {:error, term()}

  @doc """
  Checks one Plugin-owned state proposal before a terminal Turn commits.

  The context contains the proposed owned state, next state version, and the
  Plugin's transient admission input from this Turn.
  Return `:ok` to proceed or `{:error, reason}` to fail the Turn.
  Return `{:error, :indeterminate}` when the write outcome is unknown.
  An activation supports one state-owning callback and uses `commit_timeout`.
  With Jido persistence enabled, return `{:with_checkpoint, change}` to
  submit a transient change to the Store's optional `commit_with/3`.
  The Store must commit it and the checkpoint in one transaction.
  Make external writes here only when Jido persistence is disabled.
  """
  @callback before_commit(term() | nil, Jido.Plugin.Context.Commit.t(), keyword()) ::
              :ok | {:with_checkpoint, term()} | {:error, term()}

  @doc """
  Runs after a successful Turn commit and before Directive dispatch.

  Hooks run in declaration order, including commits with unchanged state.
  The callback receives its exact committed owned value and revision. It cannot
  replace state or return Directives. Startup, restore, and direct Agent
  commands do not invoke it.

  Agent Server runs each hook in an owned task. All hooks of one Turn share the
  finite `commit_timeout`. Failure or timeout skips later hooks and Directives,
  and the Server stays ready for the next Turn. Read the failure from the
  `[:jido, :agent_server, :effects, :stop]` Telemetry event, whose outcome has
  stage `:after_commit`. The commit and the
  result already sent to the caller stay intact.
  Hooks are not replayed. Rebuild live state from `Jido.Plugin.Init` on startup
  and runtime replacement. Use Telemetry for optional observation.
  """
  @callback after_commit(term() | nil, Jido.Plugin.Context.Commit.t(), keyword()) ::
              :ok | {:error, term()}
  @callback dump(term(), Jido.Plugin.Context.Persistence.t(), keyword()) ::
              {:ok, term()} | {:error, term()}
  @callback load(term(), Jido.Plugin.Context.Persistence.t(), keyword()) ::
              {:ok, term()} | {:error, term()}

  @owner_callbacks [
    agent: [prepare: 2, prepare_route_input: 4, select_route: 2, state_spec: 1, init_state: 1, directives: 1, reduce: 2],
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
  @optional_callbacks Enum.flat_map(@owner_callbacks, &elem(&1, 1))
  @use_options [:vsn, :option_keys, :id, :sections, :imports]

  @doc false
  @spec owner_callbacks() :: [{:agent | :agent_server | :persistence, keyword(arity())}]
  def owner_callbacks, do: @owner_callbacks

  @doc "Defines a Plugin. Implement only the callbacks it needs."
  defmacro __using__(opts) do
    opts = validate_use_options!(opts)
    option_keys = normalize_option_keys!(Keyword.get(opts, :option_keys, []))

    quote location: :keep do
      use Jido.Agent.Extension,
        id: unquote(Keyword.get(opts, :id, Atom.to_string(__CALLER__.module))),
        vsn: unquote(Keyword.get(opts, :vsn, 1)),
        sections: unquote(Keyword.get(opts, :sections, [])),
        imports: unquote(Keyword.get(opts, :imports, []))

      @behaviour Jido.Plugin
      @before_compile Jido.Plugin
      @jido_plugin_vsn unquote(Keyword.get(opts, :vsn, 1))
      @jido_plugin_option_keys unquote(Macro.escape(option_keys))
    end
  end

  @doc false
  defmacro __before_compile__(env) do
    owners =
      for {owner, callbacks} <- @owner_callbacks do
        selected = Enum.any?(callbacks, &Module.defines?(env.module, &1, :def))
        {owner, if(selected, do: env.module)}
      end

    runtime? = Enum.any?(owners, fn {_owner, module} -> not is_nil(module) end)

    if runtime? do
      quote do
        @doc false
        def __jido_plugin__ do
          struct!(
            Jido.Plugin.Manifest,
            unquote(owners) ++
              [
                module: __MODULE__,
                vsn: @jido_plugin_vsn,
                option_keys: @jido_plugin_option_keys
              ]
          )
        end
      end
    else
      quote do: :ok
    end
  end

  @doc false
  @spec directive_owner([Jido.Plugin.Spec.t()], struct()) :: Jido.Plugin.Spec.t() | nil
  def directive_owner(specs, %{__struct__: directive_module}) when is_list(specs) do
    Enum.find(specs, fn
      %{agent: %Jido.Plugin.Spec.Agent{directive_modules: modules}} ->
        directive_module in modules

      _spec ->
        false
    end)
  end

  def directive_owner(_specs, _directive), do: nil

  @doc false
  @spec invoke(module(), module(), atom(), [term()], String.t()) ::
          term() | {:error, Exception.t()}
  def invoke(package, facet, function, args, message) do
    apply(facet, function, args)
  rescue
    error -> {:error, callback_error(message, package, function, :error, error)}
  catch
    kind, reason -> {:error, callback_error(message, package, function, kind, reason)}
  end

  @doc false
  @spec invalid_callback(String.t(), module(), module(), map()) :: {:error, Exception.t()}
  def invalid_callback(message, package, _facet, details \\ %{}) do
    {:error,
     execution_error(
       message,
       package,
       Map.put_new(details, :code, :plugin_invalid_callback_result)
     )}
  end

  @doc false
  @spec validation_error(String.t(), map()) :: {:error, Exception.t()}
  def validation_error(message, details) do
    {:error, Error.validation_error(message, kind: :config, details: details)}
  end

  @doc false
  @spec execution_error(String.t(), module(), map()) :: Exception.t()
  def execution_error(message, package, details) do
    Error.execution_error(message,
      details: Map.put(details, :plugin, package)
    )
  end

  defp callback_error(message, package, callback, :error, error) do
    execution_error(message, package, %{
      code: :plugin_callback_failed,
      callback: callback,
      error: error
    })
  end

  defp callback_error(message, package, callback, kind, reason) do
    execution_error(message, package, %{
      code: :plugin_callback_failed,
      callback: callback,
      kind: kind,
      reason: reason
    })
  end

  defp validate_use_options!(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "use Jido.Plugin options must be a keyword list"
    end

    keys = Keyword.keys(opts)

    if Enum.uniq(keys) != keys do
      raise ArgumentError, "use Jido.Plugin options must be unique"
    end

    unknown = keys -- @use_options

    if unknown != [] do
      raise ArgumentError,
            "use Jido.Plugin does not accept options #{inspect(unknown)}; " <>
              "define callbacks in the Plugin module without roles or facet selectors"
    end

    opts
  end

  defp normalize_option_keys!(value) do
    if Keyword.keyword?(value) do
      owners = Keyword.keys(value)

      if Enum.uniq(owners) != owners do
        raise ArgumentError, "use Jido.Plugin option owners must be unique"
      end

      validate_option_keys!(value, value)
    else
      invalid_option_keys!(value)
    end
  end

  defp validate_option_keys!(entries, source) do
    owners = Keyword.keys(@owner_callbacks)

    valid? =
      Enum.all?(entries, fn {owner, keys} ->
        owner in owners and is_list(keys) and Enum.all?(keys, &is_atom/1) and
          Enum.uniq(keys) == keys
      end)

    if valid?, do: Map.new(entries), else: invalid_option_keys!(source)
  end

  defp invalid_option_keys!(value) do
    raise ArgumentError,
          "use Jido.Plugin option_keys must map each callback owner to unique atom keys; " <>
            "got: #{inspect(value)}"
  end
end
