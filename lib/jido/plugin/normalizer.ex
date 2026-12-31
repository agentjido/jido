defmodule Jido.Plugin.Normalizer do
  @moduledoc false

  alias Jido.Agent.Directive.Kind, as: DirectiveKind
  alias Jido.Joi
  alias Jido.Plugin, as: PluginBoundary
  alias Jido.Plugin.{Manifest, Spec}
  alias Jido.Plugin.Spec.Agent, as: AgentSpec
  alias Jido.Plugin.Spec.Persistence, as: PersistenceSpec
  alias Jido.Plugin.Spec.Runtime, as: ServerSpec

  @server_capabilities Jido.Plugin.owner_callbacks()[:agent_server]
                       |> Keyword.delete(:validate_options)

  @doc false
  @spec normalize_all([Jido.Plugin.declaration()] | [Spec.t()]) ::
          {:ok, [Spec.t()]} | {:error, term()}
  def normalize_all(declarations) when is_list(declarations) do
    with {:ok, specs} <- normalize_specs(declarations, &normalize/1),
         :ok <- unique_packages(specs),
         :ok <- unique_state_keys(specs),
         :ok <- unique_directives(specs),
         :ok <- unique_route_selector(specs) do
      {:ok, specs}
    end
  end

  def normalize_all(value),
    do: PluginBoundary.validation_error("Agent Plugins must be a list", %{plugins: value})

  @doc false
  @spec normalize_runtime([Jido.Plugin.declaration()] | [Spec.t()], keyword()) ::
          {:ok, [Spec.t()]} | {:error, term()}
  def normalize_runtime(declarations, runtime_options) do
    with :ok <- validate_runtime_options(runtime_options),
         {:ok, specs} <- normalize_all(declarations),
         do: bind_runtime_options(specs, runtime_options)
  end

  @doc false
  @spec validate_runtime_options(term()) :: :ok | {:error, term()}
  def validate_runtime_options(runtime_options) do
    valid? =
      Keyword.keyword?(runtime_options) and
        Keyword.keys(runtime_options) == Enum.uniq(Keyword.keys(runtime_options)) and
        Enum.all?(runtime_options, fn {plugin, options} ->
          is_atom(plugin) and plugin not in [nil, true, false] and
            Keyword.keyword?(options) and
            Keyword.keys(options) == Enum.uniq(Keyword.keys(options))
        end)

    if valid?,
      do: :ok,
      else:
        PluginBoundary.validation_error("Plugin runtime options are invalid", %{
          runtime_options: runtime_options
        })
  end

  @doc false
  @spec canonical_declarations([Jido.Plugin.declaration()] | [Spec.t()]) ::
          {:ok, [{module(), keyword()}]} | {:error, term()}
  def canonical_declarations(declarations) do
    with {:ok, specs} <- normalize_all(declarations) do
      {:ok, Enum.map(specs, &{&1.module, &1.options})}
    end
  end

  # Normalize declaration syntax without loading current Plugin contracts.
  @doc false
  @spec declarations(term()) :: {:ok, [{module(), keyword()}]} | {:error, Exception.t()}
  def declarations(values) when is_list(values) do
    with {:ok, values} <- normalize_specs(values, &declaration/1),
         do:
           {:ok,
            Enum.map(values, fn
              %Spec{module: module, options: options} -> {module, options}
              declaration -> declaration
            end)}
  end

  def declarations(values),
    do: PluginBoundary.validation_error("Agent Plugins must be a list", %{plugins: values})

  defp bind_runtime_options(specs, runtime_options) do
    specs
    |> Enum.reduce_while({:ok, []}, fn spec, {:ok, bound} ->
      case bind_runtime_spec(spec, runtime_options) do
        {:ok, spec} -> {:cont, {:ok, [spec | bound]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, specs} -> {:ok, Enum.reverse(specs)}
      {:error, _reason} = error -> error
    end
  end

  defp bind_runtime_spec(%Spec{module: module} = spec, runtime_options) do
    case Keyword.fetch(runtime_options, module) do
      :error ->
        {:ok, spec}

      {:ok, []} ->
        {:ok, spec}

      {:ok, options} ->
        with :ok <- validate_runtime_option_keys(spec.manifest, options),
             %ServerSpec{} = server <- spec.agent_server,
             merged = Keyword.merge(server.options, options),
             :ok <- validate_server_options(server.package, server.module, merged) do
          {:ok, %{spec | agent_server: %{server | options: merged}}}
        else
          nil -> invalid_runtime_options(module, Keyword.keys(options), [])
          {:error, _reason} = error -> error
        end
    end
  end

  defp validate_runtime_option_keys(%Manifest{} = manifest, options) do
    server_keys = Map.get(manifest.option_keys, :agent_server, [])

    other_keys =
      manifest.option_keys
      |> Map.take([:agent, :persistence])
      |> Map.values()
      |> List.flatten()

    allowed = server_keys -- other_keys
    invalid = Keyword.keys(options) -- allowed

    if invalid == [] do
      :ok
    else
      invalid_runtime_options(manifest.module, invalid, allowed)
    end
  end

  defp invalid_runtime_options(plugin, invalid_keys, allowed) do
    PluginBoundary.validation_error(
      "Plugin runtime options can contain only AgentServer-owned options",
      %{plugin: plugin, invalid_keys: invalid_keys, allowed: allowed}
    )
  end

  defp normalize_specs(values, prepare) do
    {specs, declarations} = Enum.split_with(values, &match?(%Spec{}, &1))

    cond do
      declarations == [] ->
        validate_normalized_specs(values)

      specs != [] ->
        PluginBoundary.validation_error(
          "Agent Plugin declarations cannot mix normalized specs and declarations",
          %{normalized_specs: specs, declarations: declarations}
        )

      true ->
        normalize_declarations(declarations, prepare)
    end
  end

  defp validate_normalized_specs(specs) do
    if Enum.all?(specs, &match?(%Spec{manifest: %Manifest{}}, &1)) do
      validate_manifest_specs(specs)
    else
      PluginBoundary.validation_error("Plugin specs require a manifest", %{specs: specs})
    end
  end

  defp validate_manifest_specs(specs) do
    specs
    |> Enum.reduce_while({:ok, []}, fn spec, {:ok, validated} ->
      case validate_normalized_spec(spec) do
        :ok -> {:cont, {:ok, [spec | validated]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, validated} -> {:ok, Enum.reverse(validated)}
      {:error, _reason} = error -> error
    end
  end

  defp validate_normalized_spec(%Spec{module: module, options: options, manifest: %Manifest{} = manifest} = spec) do
    with :ok <- ensure_loaded(module),
         true <- Keyword.keyword?(options),
         true <- manifest.module === module,
         {:ok, ^manifest} <- Manifest.validate(manifest, options),
         :ok <- validate_package_callbacks(manifest),
         :ok <- validate_authoring_identity(manifest),
         :ok <- validate_normalized_agent(spec.agent, manifest, options),
         :ok <- validate_normalized_server(spec.agent_server, manifest, options),
         :ok <- validate_normalized_persistence(spec.persistence, manifest, options),
         :ok <- validate_pair(module, spec.agent, spec.agent_server, spec.persistence) do
      :ok
    else
      false -> invalid_normalized_spec(spec)
      {:error, _reason} = error -> error
    end
  end

  defp validate_normalized_agent(nil, %Manifest{agent: nil}, _options), do: :ok

  defp validate_normalized_agent(
         %AgentSpec{} = agent,
         %Manifest{agent: facet} = manifest,
         options
       ) do
    expected_options = Manifest.options_for(manifest, :agent, options)

    declared_state =
      case {agent.state_key, agent.state_schema} do
        {nil, nil} -> :none
        state_spec -> state_spec
      end

    with true <- agent.package === manifest.module,
         true <- agent.module === facet,
         true <- agent.options === expected_options,
         true <- agent.route_selector? === function_exported?(facet, :select_route, 2),
         {:ok, {_state_key, _state_schema}} <-
           validate_state_spec(declared_state, manifest.module),
         {:ok, _directive_modules} <-
           validate_directive_modules(agent.directive_modules, manifest.module, facet),
         :ok <-
           validate_agent_contract(
             manifest.module,
             facet,
             agent.state_key,
             agent.directive_modules
           ) do
      :ok
    else
      false -> invalid_normalized_owner(manifest.module, :agent, agent)
      {:error, _reason} = error -> error
    end
  end

  defp validate_normalized_agent(agent, manifest, _options),
    do: invalid_normalized_owner(manifest.module, :agent, agent)

  defp validate_normalized_server(nil, %Manifest{agent_server: nil}, _options), do: :ok

  defp validate_normalized_server(
         %ServerSpec{} = server,
         %Manifest{agent_server: facet} = manifest,
         options
       ) do
    expected_options = Manifest.options_for(manifest, :agent_server, options)

    with true <- server.package === manifest.module,
         true <- server.module === facet,
         true <- server.options === expected_options,
         true <- server.dispatch? === function_exported?(facet, :dispatch, 4),
         true <- server.runtime? === function_exported?(facet, :child_spec, 1),
         :ok <- validate_server_capabilities(facet) do
      :ok
    else
      false -> invalid_normalized_owner(manifest.module, :agent_server, server)
      {:error, _reason} = error -> error
    end
  end

  defp validate_normalized_server(server, manifest, _options),
    do: invalid_normalized_owner(manifest.module, :agent_server, server)

  defp validate_normalized_persistence(nil, %Manifest{persistence: nil}, _options), do: :ok

  defp validate_normalized_persistence(
         %PersistenceSpec{} = persistence,
         %Manifest{persistence: facet} = manifest,
         options
       ) do
    expected_options = Manifest.options_for(manifest, :persistence, options)

    if persistence.package === manifest.module and persistence.module === facet and
         persistence.options === expected_options and persistence.vsn === manifest.vsn and
         function_exported?(facet, :dump, 3) and function_exported?(facet, :load, 3) do
      :ok
    else
      invalid_normalized_owner(manifest.module, :persistence, persistence)
    end
  end

  defp validate_normalized_persistence(persistence, manifest, _options),
    do: invalid_normalized_owner(manifest.module, :persistence, persistence)

  defp invalid_normalized_spec(spec) do
    PluginBoundary.validation_error("Normalized Plugin spec is invalid", %{
      plugin: spec.module,
      spec: spec
    })
  end

  defp invalid_normalized_owner(plugin, owner, value) do
    PluginBoundary.validation_error("Normalized Plugin owner spec is invalid", %{
      plugin: plugin,
      owner: owner,
      spec: value
    })
  end

  defp normalize_declarations(declarations, prepare) do
    declarations
    |> Enum.reduce_while({:ok, []}, fn declaration, {:ok, specs} ->
      case prepare.(declaration) do
        {:ok, spec} -> {:cont, {:ok, [spec | specs]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, specs} -> {:ok, Enum.reverse(specs)}
      error -> error
    end
  end

  defp normalize(value) do
    with {:ok, {module, options}} <- declaration(value), do: build_spec(module, options)
  end

  defp declaration(module) when is_atom(module) and module not in [nil, true, false],
    do: {:ok, {module, []}}

  defp declaration({module, options})
       when is_atom(module) and module not in [nil, true, false] and is_list(options) do
    if Keyword.keyword?(options) do
      {:ok, {module, options}}
    else
      PluginBoundary.validation_error("Agent Plugin options must be a keyword list", %{
        plugin: module,
        options: options
      })
    end
  end

  defp declaration(declaration),
    do: PluginBoundary.validation_error("Invalid Agent Plugin declaration", %{plugin: declaration})

  defp build_spec(module, options) do
    with :ok <- ensure_loaded(module),
         {:ok, marker} <- read_package_marker(module) do
      case marker do
        %Manifest{} = manifest -> build_manifest_spec(module, options, manifest)
        _marker -> invalid_package(module)
      end
    end
  end

  defp build_manifest_spec(module, options, %Manifest{} = manifest) do
    with true <- manifest.module === module,
         {:ok, manifest} <- Manifest.validate(manifest, options),
         :ok <- validate_package_callbacks(manifest),
         :ok <- validate_authoring_identity(manifest),
         {:ok, agent} <- build_agent_spec(manifest, options),
         {:ok, server} <- build_server_spec(manifest, options),
         {:ok, persistence} <- build_persistence_spec(manifest, options),
         :ok <- validate_pair(module, agent, server, persistence) do
      {:ok, aggregate(module, options, manifest, agent, server, persistence)}
    else
      false ->
        PluginBoundary.validation_error("Plugin manifest package module does not match", %{
          plugin: module,
          manifest: manifest.module
        })

      {:error, _reason} = error ->
        error
    end
  end

  defp build_agent_spec(%Manifest{agent: nil}, _options), do: {:ok, nil}

  defp build_agent_spec(%Manifest{} = manifest, options) do
    facet = manifest.agent
    facet_options = Manifest.options_for(manifest, :agent, options)

    build_agent_values(manifest.module, facet, facet_options)
  end

  defp build_agent_values(package, facet, options) do
    with {:ok, {state_key, state_schema}} <- read_state_spec(package, facet, options),
         {:ok, directive_modules} <- read_directives(package, facet, options),
         :ok <-
           validate_agent_contract(package, facet, state_key, directive_modules) do
      {:ok,
       %AgentSpec{
         package: package,
         module: facet,
         options: options,
         state_key: state_key,
         state_schema: state_schema,
         directive_modules: directive_modules,
         route_selector?: function_exported?(facet, :select_route, 2)
       }}
    end
  end

  defp build_server_spec(%Manifest{agent_server: nil}, _options), do: {:ok, nil}

  defp build_server_spec(%Manifest{} = manifest, options) do
    facet = manifest.agent_server
    facet_options = Manifest.options_for(manifest, :agent_server, options)

    with :ok <- validate_server_capabilities(facet),
         :ok <- validate_server_options(manifest.module, facet, facet_options) do
      {:ok,
       %ServerSpec{
         package: manifest.module,
         module: facet,
         options: facet_options,
         dispatch?: function_exported?(facet, :dispatch, 4),
         runtime?: function_exported?(facet, :child_spec, 1)
       }}
    end
  end

  defp build_persistence_spec(%Manifest{persistence: nil}, _options), do: {:ok, nil}

  defp build_persistence_spec(%Manifest{} = manifest, options) do
    facet = manifest.persistence

    if function_exported?(facet, :dump, 3) and function_exported?(facet, :load, 3) do
      {:ok,
       %PersistenceSpec{
         package: manifest.module,
         module: facet,
         options: Manifest.options_for(manifest, :persistence, options),
         vsn: manifest.vsn
       }}
    else
      PluginBoundary.validation_error("Persistence Plugin facet must define dump/3 and load/3", %{
        plugin: manifest.module
      })
    end
  end

  defp validate_pair(package, agent, server, persistence) do
    cond do
      not is_nil(persistence) and (is_nil(agent) or is_nil(agent.state_key)) ->
        PluginBoundary.validation_error("Persistence Plugin facet requires a stateful Agent facet", %{
          plugin: package
        })

      dispatch_without_directives?(agent, server) ->
        PluginBoundary.validation_error("Agent Server Plugin dispatch requires Agent-owned Directives", %{
          plugin: package
        })

      unhandled_directives?(agent, server) ->
        PluginBoundary.validation_error(
          "Agent Plugin Directives must reduce state or dispatch runtime work",
          %{plugin: package}
        )

      true ->
        :ok
    end
  end

  defp dispatch_without_directives?(agent, server) do
    not is_nil(server) and server.dispatch? and
      (is_nil(agent) or agent.directive_modules == [])
  end

  defp unhandled_directives?(agent, server) do
    not is_nil(agent) and agent.directive_modules != [] and
      not reducer?(agent) and
      (is_nil(server) or not server.dispatch?)
  end

  defp read_package_marker(module) do
    if function_exported?(module, :__jido_plugin__, 0) do
      case PluginBoundary.invoke(
             module,
             module,
             :__jido_plugin__,
             [],
             "Agent Plugin marker failed"
           ) do
        {:error, _reason} = error -> error
        marker -> {:ok, marker}
      end
    else
      {:ok, :missing}
    end
  end

  defp invalid_package(module),
    do:
      PluginBoundary.validation_error("Plugin must use Jido.Plugin", %{
        plugin: module
      })

  defp validate_package_callbacks(%Manifest{module: module} = manifest) do
    mismatch =
      Enum.find(Jido.Plugin.owner_callbacks(), fn {owner, callbacks} ->
        expected = if has_any?(module, callbacks), do: module
        Manifest.facet(manifest, owner) != expected
      end)

    cond do
      Jido.Plugin not in behaviours(module) ->
        invalid_package(module)

      mismatch ->
        PluginBoundary.validation_error("Plugin manifest must match its documented callbacks", %{
          plugin: module,
          owner: elem(mismatch, 0)
        })

      true ->
        :ok
    end
  end

  defp validate_authoring_identity(%Manifest{module: module, vsn: manifest_vsn}) do
    with true <- Jido.Agent.Extension in behaviours(module),
         {:ok, id} <- read_authoring_value(module, :id),
         {:ok, vsn} <- read_authoring_value(module, :vsn),
         {:ok, authoring} <- read_authoring_value(module, :__jido_catalog_manifest__) do
      expected = %{id: id, target: module, vsn: vsn}

      if is_binary(id) and byte_size(id) > 0 and vsn === manifest_vsn and
           authoring === expected do
        :ok
      else
        PluginBoundary.validation_error("Plugin authoring identity is invalid", %{
          plugin: module,
          id: id,
          vsn: vsn,
          manifest_vsn: manifest_vsn,
          authoring: authoring
        })
      end
    else
      false -> invalid_package(module)
      {:error, _reason} = error -> error
    end
  end

  defp read_authoring_value(module, function) do
    case PluginBoundary.invoke(
           module,
           module,
           function,
           [],
           "Plugin authoring metadata failed"
         ) do
      {:error, _reason} = error -> error
      value -> {:ok, value}
    end
  end

  defp validate_server_capabilities(module) do
    cond do
      not has_any?(module, @server_capabilities) ->
        PluginBoundary.validation_error("Plugin facet defines no capability", %{
          plugin: module,
          owner: :agent_server
        })

      function_exported?(module, :await_ready, 2) and not function_exported?(module, :child_spec, 1) ->
        PluginBoundary.validation_error("Agent Server Plugin await_ready/2 requires child_spec/1", %{
          plugin: module,
          callback: {:await_ready, 2},
          requires: {:child_spec, 1}
        })

      true ->
        :ok
    end
  end

  defp validate_server_options(package, facet, options) do
    if function_exported?(facet, :validate_options, 1) do
      case PluginBoundary.invoke(
             package,
             facet,
             :validate_options,
             [options],
             "Agent Server Plugin option validation failed"
           ) do
        :ok ->
          :ok

        {:error, _reason} = error ->
          error

        result ->
          PluginBoundary.invalid_callback(
            "Agent Server Plugin validate_options/1 returned an invalid result",
            package,
            facet,
            %{result: result}
          )
      end
    else
      :ok
    end
  end

  defp read_state_spec(package, facet, options) do
    if function_exported?(facet, :state_spec, 1) do
      PluginBoundary.invoke(
        package,
        facet,
        :state_spec,
        [options],
        "Agent Plugin state_spec/1 failed"
      )
      |> validate_state_result(package)
    else
      {:ok, {nil, nil}}
    end
  end

  defp validate_state_result({:error, reason} = result, package) do
    if Joi.Schema.schema?(reason), do: validate_state_spec(result, package), else: result
  end

  defp validate_state_result(result, package), do: validate_state_spec(result, package)

  defp validate_state_spec(:none, _package), do: {:ok, {nil, nil}}

  defp validate_state_spec({nil, _schema}, package) do
    PluginBoundary.validation_error("Plugin-owned Agent state key must not be nil", %{
      plugin: package,
      state_key: nil
    })
  end

  defp validate_state_spec({:__struct__, _schema}, package) do
    PluginBoundary.validation_error("Plugin-owned Agent state key is reserved", %{
      plugin: package,
      state_key: :__struct__
    })
  end

  defp validate_state_spec({key, schema}, package)
       when is_atom(key) and not is_nil(key) and key != :__struct__ and is_struct(schema) do
    if Joi.Schema.schema?(schema) do
      case Joi.validate_static(schema) do
        :ok ->
          {:ok, {key, schema}}

        {:error, reason} ->
          PluginBoundary.validation_error("Plugin-owned Agent state schema must contain static data", %{
            plugin: package,
            state_key: key,
            reason: reason
          })
      end
    else
      PluginBoundary.validation_error("Plugin-owned Agent state schema must be a Joi schema", %{
        plugin: package,
        schema: schema
      })
    end
  end

  defp validate_state_spec(value, package) do
    PluginBoundary.validation_error("Agent Plugin state_spec/1 returned an invalid value", %{
      plugin: package,
      value: value
    })
  end

  defp read_directives(package, facet, options) do
    result =
      if function_exported?(facet, :directives, 1) do
        PluginBoundary.invoke(
          package,
          facet,
          :directives,
          [options],
          "Agent Plugin directives/1 failed"
        )
      else
        []
      end

    validate_directive_modules(result, package, facet)
  end

  defp validate_directive_modules({:error, _reason} = error, _package, _facet), do: error

  defp validate_directive_modules(directives, package, _facet) when is_list(directives) do
    if List.improper?(directives) do
      invalid_directive_list_error(package, directives)
    else
      validate_proper_directive_modules(directives, package)
    end
  end

  defp validate_directive_modules(value, package, _facet) do
    invalid_directive_list_error(package, value)
  end

  defp validate_proper_directive_modules(directives, package) do
    atom_modules? = Enum.all?(directives, &is_atom/1)

    {unloaded_index, not_struct} = directive_module_errors(directives, atom_modules?)

    cond do
      not atom_modules? ->
        PluginBoundary.validation_error("Agent Plugin Directive modules must be atoms", %{
          plugin: package,
          directives: directives
        })

      Enum.uniq(directives) != directives ->
        PluginBoundary.validation_error("Agent Plugin Directive modules must be unique", %{
          plugin: package,
          directives: directives
        })

      not is_nil(unloaded_index) ->
        PluginBoundary.validation_error("Agent Plugin Directive modules must be loaded", %{
          plugin: package,
          directive: Enum.at(directives, unloaded_index)
        })

      not_struct != nil ->
        PluginBoundary.validation_error("Agent Plugin Directive modules must define a struct", %{
          plugin: package,
          directive: not_struct
        })

      Enum.any?(directives, &DirectiveKind.built_in_module?/1) ->
        PluginBoundary.validation_error("Agent Plugin cannot own a built-in Directive", %{
          plugin: package
        })

      true ->
        {:ok, directives}
    end
  end

  defp directive_module_errors(directives, atom_modules?) do
    unloaded_index =
      if atom_modules?,
        do: Enum.find_index(directives, &(is_nil(&1) or not Code.ensure_loaded?(&1)))

    not_struct =
      if atom_modules? and is_nil(unloaded_index),
        do: Enum.find(directives, &(not function_exported?(&1, :__struct__, 0)))

    {unloaded_index, not_struct}
  end

  defp invalid_directive_list_error(package, value) do
    PluginBoundary.validation_error("Agent Plugin directives/1 must return a list", %{
      plugin: package,
      directives: value
    })
  end

  defp validate_agent_contract(package, facet, state_key, directives) do
    reducer? = function_exported?(facet, :reduce, 2)
    invalid_directive = Enum.find(directives, &(not DirectiveKind.validator?(&1)))

    cond do
      function_exported?(facet, :validate_directive, 2) ->
        PluginBoundary.validation_error(
          "Agent Plugin Directive validation belongs to the Directive module",
          %{plugin: package, callback: {:validate_directive, 2}}
        )

      function_exported?(facet, :update_state, 3) ->
        PluginBoundary.validation_error("Agent Plugin state middleware must define reduce/2", %{
          plugin: package,
          callback: {:update_state, 3}
        })

      invalid_directive ->
        PluginBoundary.validation_error("Agent Plugin Directive must define validate/1", %{
          plugin: package,
          directive: invalid_directive
        })

      is_nil(state_key) and function_exported?(facet, :init_state, 1) ->
        PluginBoundary.validation_error("Agent Plugin init_state/1 requires state_spec/1", %{plugin: package})

      reducer? and is_nil(state_key) ->
        PluginBoundary.validation_error("Agent Plugin reduce/2 requires state_spec/1", %{
          plugin: package
        })

      true ->
        :ok
    end
  end

  defp reducer?(%AgentSpec{module: module}), do: function_exported?(module, :reduce, 2)

  defp unique_packages(specs) do
    unique_by(specs, & &1.module, "Agent Plugin modules must be unique", :plugin)
  end

  defp unique_state_keys(specs) do
    specs
    |> Enum.reject(&(is_nil(&1.agent) or is_nil(&1.agent.state_key)))
    |> unique_by(& &1.agent.state_key, "Plugin-owned Agent state keys must be unique", :state_key)
  end

  defp unique_directives(specs) do
    specs
    |> Enum.flat_map(fn spec ->
      case spec.agent do
        %AgentSpec{} = agent -> Enum.map(agent.directive_modules, &{&1, spec.module})
        nil -> []
      end
    end)
    |> unique_by(&elem(&1, 0), "Agent Plugin Directive ownership must be unique", :directive)
  end

  defp unique_route_selector(specs) do
    selectors =
      Enum.filter(specs, fn
        %{agent: %AgentSpec{route_selector?: true}} -> true
        _spec -> false
      end)

    case selectors do
      [] ->
        :ok

      [_selector] ->
        :ok

      _selectors ->
        PluginBoundary.validation_error("Only one Agent Plugin can select routes", %{
          plugins: Enum.map(selectors, & &1.module)
        })
    end
  end

  defp unique_by(values, key_fun, message, detail_key) do
    case values
         |> Enum.group_by(key_fun)
         |> Enum.find(fn {_key, group} -> match?([_first, _second | _rest], group) end) do
      nil -> :ok
      {key, group} -> PluginBoundary.validation_error(message, %{detail_key => key, declarations: group})
    end
  end

  defp aggregate(module, options, manifest, agent, server, persistence) do
    %Spec{
      module: module,
      options: options,
      manifest: manifest,
      agent: agent,
      agent_server: server,
      persistence: persistence
    }
  end

  defp behaviours(module) do
    module.module_info(:attributes)
    |> Keyword.get_values(:behaviour)
    |> List.flatten()
  end

  defp ensure_loaded(module) when is_atom(module) and module not in [nil, true, false] do
    case Code.ensure_loaded(module) do
      {:module, ^module} ->
        :ok

      {:error, reason} ->
        PluginBoundary.validation_error("Agent Plugin could not be loaded", %{
          plugin: module,
          reason: reason
        })
    end
  end

  defp ensure_loaded(module) do
    PluginBoundary.validation_error("Agent Plugin could not be loaded", %{
      plugin: module,
      reason: :invalid_module
    })
  end

  defp has_any?(module, callbacks) do
    Enum.any?(callbacks, fn {function, arity} -> function_exported?(module, function, arity) end)
  end
end
