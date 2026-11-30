defmodule Jido.Agent.DSL do
  @moduledoc false
  alias Jido.Agent.{Extension, Validation}
  alias Jido.Agent.Plugin.Declaration
  alias Jido.Catalog
  alias Jido.Error
  alias Spark.Dsl.Extension, as: E

  @ecto_state_provider Jido.Plugin.EctoState

  use Spark.Dsl,
    many_extension_kinds: [:plugin_providers],
    untyped_extensions?: false,
    default_extensions: [
      plugin_providers: [Jido.Agent.DSL.Extension, Jido.Agent.DSL.Topology]
    ],
    opt_schema: [
      id: [type: :string, required: true],
      name: [type: :string, required: true],
      description: [type: :string],
      vsn: [type: :pos_integer, default: 1],
      metadata: [type: :any],
      plugin_declarations: [type: :any, default: []]
    ]

  @impl true
  def handle_before_compile(opts) do
    helpers =
      quote unquote: false do
        for route <- @agent_definition.routes,
            route.as != nil and not Jido.Agent.Schema.wildcard?(route.path) do
          helper = String.to_atom(Atom.to_string(route.as) <> "_signal")
          bang_helper = String.to_atom(Atom.to_string(route.as) <> "_signal!")

          @doc "Builds an input Signal without target validation or execution."
          @spec unquote(helper)(map(), keyword() | map()) ::
                  {:ok, Jido.Signal.t()} | {:error, term()}
          def unquote(helper)(data \\ %{}, opts \\ []),
            do: Jido.Agent.DSL.input_signal(@agent_definition, unquote(route.path), data, opts)

          @doc "Builds an input Signal or raises for an invalid Signal input. It does not validate or run the target."
          @spec unquote(bang_helper)(map(), keyword() | map()) :: Jido.Signal.t() | no_return()
          def unquote(bang_helper)(data \\ %{}, opts \\ []),
            do: Jido.Agent.DSL.input_signal!(@agent_definition, unquote(route.path), data, opts)
        end
      end

    quote do
      @agent_definition Jido.Agent.DSL.build!(
                          @spark_dsl_config,
                          unquote(Macro.escape(opts)),
                          __ENV__
                        )
      @behaviour Jido.Agent

      @doc "Returns this Agent definition version."
      @spec vsn() :: pos_integer()
      def vsn, do: @agent_definition.vsn

      @doc "Returns the complete state schema, including Plugin-owned fields."
      @spec schema() :: Zoi.schema()
      def schema, do: Jido.Agent.schema(definition())

      @doc false
      def __jido_catalog_manifest__ do
        [
          %{id: unquote(opts[:id]), vsn: vsn(), target: __MODULE__},
          %{name: :schema, target: schema()}
        ]
      end

      @doc "Returns the Action or Flow target for one exact executable route."
      @spec route_executable!(Jido.Agent.Route.route_ref()) :: module() | no_return()
      def route_executable!(reference) do
        case Jido.Agent.Route.resolve(@agent_definition.routes, reference) do
          {:ok, %{handler: %{kind: :executable, target: target}}} ->
            %{target: target} = Jido.Agent.Route.executable(target) |> Jido.Error.unwrap!()

            target

          {:ok, %{handler: %{kind: kind, target: target}}} when kind in [:action, :flow] ->
            target

          {:ok, _route} ->
            raise ArgumentError,
                  "route is not executable in #{inspect(__MODULE__)}: #{inspect(reference)}"

          {:error, error} ->
            raise ArgumentError,
                  "unknown executable route in #{inspect(__MODULE__)}: #{inspect(reference)} " <>
                    "(#{Exception.message(error)})"
        end
      end

      @doc "Evaluates one Signal against an Agent value. See `Jido.Agent.cmd/3`."
      @spec cmd(Jido.Agent.instance(), Jido.Signal.t()) :: Jido.Agent.command_result()
      @spec cmd(Jido.Agent.instance(), Jido.Signal.t(), keyword()) ::
              Jido.Agent.command_result()
      def cmd(agent, signal, opts \\ []), do: Jido.Agent.cmd(agent, signal, opts)

      @doc "Returns this module's validated neutral Agent definition."
      @spec definition() :: Jido.Agent.definition()
      def definition, do: Jido.Agent.DSL.definition!(@agent_definition)

      @doc false
      def __jido_definition__(opts), do: Jido.Agent.DSL.definition(@agent_definition, opts)

      @doc "Builds and validates one instance of this Agent."
      @spec instantiate(keyword() | map()) ::
              {:ok, Jido.Agent.instance()} | {:error, term()}
      def instantiate(opts \\ []), do: Jido.Agent.instantiate(__MODULE__, opts)

      @doc "Builds one instance of this Agent or raises its validation error."
      @spec instantiate!(keyword() | map()) :: Jido.Agent.instance() | no_return()
      def instantiate!(opts \\ []), do: Jido.Agent.instantiate!(__MODULE__, opts)
      unquote(helpers)
      @doc false
      def __jido_location__, do: {__ENV__.file, __ENV__.line}
      @after_verify {Jido.Agent.DSL, :verify!}
    end
  end

  @doc false
  def options!(quoted_options, caller) do
    options = prepare_options!(quoted_options, caller)

    case Declaration.normalize(Keyword.get(options, :plugins, [])) do
      {:ok, declarations} ->
        options
        |> Keyword.delete(:plugins)
        |> Keyword.put(:plugin_providers, Enum.map(declarations, & &1.provider))
        |> Keyword.put(:plugin_declarations, declarations)

      {:error, error} ->
        raise error
    end
  end

  @doc false
  @spec prepare_options!(Macro.t(), Macro.Env.t()) :: keyword()
  def prepare_options!(quoted_options, %Macro.Env{} = caller) do
    {options, _binding} = Code.eval_quoted(quoted_options, [], caller)

    unless Keyword.keyword?(options) and
             Enum.uniq(Keyword.keys(options)) == Keyword.keys(options) do
      raise ArgumentError, "Agent requires unique keyword options"
    end

    options = Keyword.put_new(options, :id, Atom.to_string(caller.module))

    case Catalog.validate_identifier(options[:id]) do
      :ok -> options
      {:error, error} -> raise error
    end
  end

  @doc false
  def input_signal(definition, type, data, opts \\ []) do
    with {:ok, opts} <- Jido.Agent.Schema.options(opts, [:source, :id, :time, :subject, :datacontenttype]),
         source = Map.get(opts, :source, definition.signal_source),
         :ok <- Jido.Error.prefix_result_path(Jido.Agent.Schema.nonempty(source), :source),
         :ok <- Jido.Agent.Schema.plain_map(data) do
      Jido.Signal.new(type, data, Map.put(opts, :source, source))
    end
  end

  @doc false
  def input_signal!(definition, type, data, opts \\ []) do
    case input_signal(definition, type, data, opts) do
      {:ok, signal} -> signal
      {:error, %{__exception__: true} = error} -> raise error
      {:error, reason} -> raise ArgumentError, "invalid input Signal: #{inspect(reason)}"
    end
  end

  @impl true
  def verify(_module, _opts), do: :ok

  def verify!(module) do
    case module.__jido_definition__(related?: true) do
      {:ok, _} -> :ok
      {:error, error} -> raise compile_error(module, module.__jido_location__(), error)
    end
  rescue
    error in Error.ValidationError -> raise compile_error(module, module.__jido_location__(), error)
  end

  defp compile_error(module, {file, line}, error) do
    CompileError.exception(
      file: file,
      line: line,
      description:
        "#{inspect(module)}: #{Exception.message(error)} " <>
          "(code: #{inspect(Map.get(error, :code))}, path: #{inspect(Map.get(error, :path))}, " <>
          "details: #{inspect(Map.get(error, :details))})"
    )
  end

  @doc false
  @spec prepend_plugin(keyword(), Jido.Plugin.declaration()) :: keyword()
  def prepend_plugin(options, plugin) do
    options = validate_keyword!(options)
    plugins = Keyword.get(options, :plugins, [])

    unless is_list(plugins), do: raise(ArgumentError, "Agent plugins must be a list")

    plugins = if plugin in plugins, do: plugins, else: [plugin | plugins]

    Keyword.delete(options, :plugins) ++ [plugins: plugins]
  end

  def definition!(draft), do: draft |> definition(related?: true) |> Error.unwrap!()

  @doc false
  def definition(draft, opts) do
    routes =
      Enum.map(draft.routes, fn
        %{handler: %{kind: :executable, target: target}} = route ->
          %{route | handler: Error.unwrap!(Jido.Agent.Route.executable(target))}

        route ->
          route
      end)

    draft |> Map.put(:routes, routes) |> Validation.define(opts)
  end

  @doc false
  @spec register_plugin!(Jido.Plugin.declaration(), Macro.Env.t()) :: :ok
  def register_plugin!(declaration, caller) do
    unless Module.has_attribute?(caller.module, :__jido_body_plugins__) do
      raise CompileError,
        file: caller.file,
        line: caller.line,
        description: "declare the Plugin after use Jido.Agent"
    end

    Module.put_attribute(caller.module, :__jido_body_plugins__, declaration)
  end

  @doc false
  def emit_inline_action!([target, function, path, config, caller]) do
    Jido.Action.Inline.Compiler.create_action!(target, function, path, config, caller)

    # Validate against this declaration without consulting a loaded Action module.
    schemas = Module.get_attribute(caller.module, :__jido_inline_route_schemas__, %{})
    Module.put_attribute(caller.module, :__jido_inline_route_schemas__, Map.put(schemas, target, config.output_schema))
  end

  def build!(dsl, opts, caller) do
    module = caller.module
    body_plugins = module |> Module.get_attribute(:__jido_body_plugins__, []) |> Enum.reverse()
    body_plugins = ecto_declaration(dsl, module) ++ body_plugins

    result =
      with {:ok, declarations} <- Declaration.append(opts[:plugin_declarations], body_plugins),
           {:ok, entries} <- Extension.lower(declarations, dsl) do
        input =
          opts
          |> Keyword.take([:name, :description, :vsn, :metadata])
          |> Map.new()
          |> Map.merge(%{
            module: module,
            schema: E.get_opt(dsl, [:__state__], :schema, Zoi.object(%{}, unrecognized_keys: :preserve)),
            initial_state: E.get_opt(dsl, [:__state__], :initial_state, %{}),
            signal_source: E.get_opt(dsl, [:__routes__], :signal_source),
            routes:
              Enum.map(
                E.get_entities(dsl, [:__routes__]),
                &Map.take(&1, [:path, :handler, :state, :reply, :as, :defaults])
              ),
            topology: Jido.Agent.DSL.Topology.lower(dsl),
            plugins: entries
          })

        with {:ok, definition} <- Validation.define(input, related?: false) do
          {:ok, Jido.Schema.canonicalize(definition), length(input.routes)}
        end
      end

    case result do
      {:ok, definition, declared_route_count} ->
        validate_declared_routes!(definition, declared_route_count, caller)

      {:error, error} ->
        raise Spark.Error.DslError,
          module: module,
          path: error.path,
          message: Exception.message(error)
    end
  end

  defp validate_declared_routes!(definition, declared_route_count, caller) do
    # Plugin routes are appended after routes declared by the Agent.
    routes = Enum.take(definition.routes, declared_route_count)
    schemas = Module.get_attribute(caller.module, :__jido_inline_route_schemas__, %{})

    case Validation.validate_declared_routes(routes, definition.signal_source, schemas) do
      :ok ->
        definition

      {:error, error} ->
        details = Map.put_new(error.details, :definition, definition.name)
        raise compile_error(caller.module, {caller.file, caller.line}, %{error | details: details})
    end
  end

  defp ecto_declaration(dsl, module) do
    case E.fetch_opt(dsl, [:__state__], :ecto) do
      {:ok, schema} ->
        if Enum.any?([:schema, :initial_state], &match?({:ok, _}, E.fetch_opt(dsl, [:__state__], &1))) do
          raise Spark.Error.DslError,
            module: module,
            path: [:state, :ecto],
            message: "Agent state cannot combine ecto with schema or initial_state"
        end

        case Code.ensure_compiled(@ecto_state_provider) do
          {:module, provider} ->
            [{provider, %{schema: schema}}]

          {:error, _reason} ->
            raise Spark.Error.DslError,
              module: module,
              path: [:state, :ecto],
              message: "Ecto Agent state requires the optional ecto_sql dependency"
        end

      :error ->
        []
    end
  end

  defp validate_keyword!(options) do
    unless Keyword.keyword?(options) and Enum.uniq(Keyword.keys(options)) == Keyword.keys(options),
      do: raise(ArgumentError, "Agent requires unique keyword options")

    options
  end
end
