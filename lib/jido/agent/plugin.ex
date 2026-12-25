defmodule Jido.Agent.Plugin do
  alias Jido.Joi

  @moduledoc """
  Executes the Agent callbacks of `Jido.Plugin`.

  Before route selection, an Agent Plugin can inspect the complete Agent state,
  reject a Signal, or prepare one portable package-owned input for execution.
  It cannot change the Signal, caller context, route, or Agent state.

  After route selection, the route input callbacks can prepare the parameters
  that the selected Action or Flow will validate.

  An Agent Plugin can also own one field in the complete Agent state map and
  one or more Directive types. After executable success, it can inspect the
  current candidate state and validated Directives. It can reduce only its
  owned field.
  """

  alias Jido.Agent.Plugin.{Preparation, RouteSelection}
  alias Jido.Agent.{Route, Schema}
  alias Jido.Error
  alias Jido.Plugin, as: PluginBoundary
  alias Jido.Plugin.Input
  alias Jido.Plugin.Normalizer
  alias Jido.Plugin.Spec.Agent, as: Spec
  alias Jido.Signal

  @doc false
  @spec declarations(map()) :: [{module(), [{term(), term()}]}]
  def declarations(%{plugins: entries}) when is_list(entries) do
    for %{provider: module, data: data} <- entries,
        Code.ensure_loaded?(module) and function_exported?(module, :__jido_plugin__, 0),
        do: {module, Enum.sort(data)}
  end

  @type state_spec :: :none | {atom(), Joi.schema()}

  @doc false
  @spec compose_schema(Joi.schema(), [Jido.Plugin.declaration()] | [Jido.Plugin.Spec.t()]) ::
          {:ok, Joi.schema()} | {:error, term()}
  def compose_schema(domain_schema, declarations) do
    if field_object?(domain_schema) do
      with {:ok, specs} <- Normalizer.normalize_all(declarations),
           do: compose_schema_from_specs(domain_schema, specs)
    else
      compose_schema_from_specs(domain_schema, [])
    end
  end

  # Callers pass the specifications from the current validation result.
  @doc false
  @spec compose_schema_from_specs(Joi.schema(), [Jido.Plugin.Spec.t()]) ::
          {:ok, Joi.schema()} | {:error, Exception.t()}
  def compose_schema_from_specs(domain_schema, plugin_specs) do
    with true <- field_object?(domain_schema),
         {:ok, fields} <- Joi.Schema.fields(domain_schema) do
      agent_specs = specs(plugin_specs)

      extend_schema(domain_schema, fields, agent_specs)
    else
      _ ->
        PluginBoundary.validation_error("Agent domain schema must be a field-based Joi object", %{
          schema: domain_schema
        })
    end
  end

  defp extend_schema(domain_schema, fields, agent_specs) do
    with :ok <- state_key_conflicts(fields, agent_specs) do
      plugin_fields =
        for %Spec{state_key: key, state_schema: schema} <- agent_specs,
            not is_nil(key),
            into: %{},
            do: {key, schema}

      extended = Joi.extend(domain_schema, plugin_fields)
      {:ok, extended_fields} = Joi.Schema.fields(extended)
      {:ok, Joi.Schema.put_fields(domain_schema, extended_fields)}
    end
  end

  defp field_object?(schema) do
    Joi.Schema.kind(schema) == :map and
      match?({:ok, fields} when is_list(fields), Joi.Schema.fields(schema))
  end

  @doc false
  @spec specs([Jido.Plugin.Spec.t()]) :: [Spec.t()]
  def specs(plugin_specs) do
    Enum.flat_map(plugin_specs, fn
      %{agent: %Spec{} = spec} -> [spec]
      %Spec{} = spec -> [spec]
      _spec -> []
    end)
  end

  @doc false
  @spec prepare(map(), Signal.t(), [Jido.Plugin.Spec.t()] | [Spec.t()]) ::
          {:ok, %{optional(module()) => Input.t()}} | {:error, term()}
  def prepare(agent, %Signal{} = signal, plugin_specs) do
    with {:ok, candidates} <- Route.matching(agent, signal.type) do
      plugin_specs
      |> specs()
      |> Enum.reduce_while({:ok, %{}}, fn spec, {:ok, inputs} ->
        prepare_input(agent, signal, candidates, spec, inputs)
      end)
    end
  end

  defp prepare_input(agent, signal, candidates, spec, inputs) do
    case prepare_one(agent, signal, candidates, spec) do
      :none ->
        {:cont, {:ok, inputs}}

      {:ok, input} ->
        package_input = %Input{} |> Input.put_prepared(input)
        {:cont, {:ok, Map.put(inputs, spec.package, package_input)}}

      {:error, _reason} = error ->
        {:halt, error}
    end
  end

  @doc false
  @spec select_route(
          map(),
          Signal.t(),
          %{optional(module()) => Input.t()},
          [Jido.Plugin.Spec.t()] | [Spec.t()]
        ) :: {:ok, map()} | {:error, term()}
  def select_route(agent, %Signal{} = signal, inputs, plugin_specs) do
    selectors = Enum.filter(specs(plugin_specs), & &1.route_selector?)

    case selectors do
      [] ->
        Route.select(agent, signal.type)

      [%Spec{} = selector] ->
        select_with_plugin(agent, signal, inputs, selector)

      selectors ->
        PluginBoundary.validation_error("Only one Agent Plugin can select routes", %{
          plugins: Enum.map(selectors, & &1.package)
        })
    end
  end

  @doc false
  @spec prepare_route_input(map(), map(), map(), [Spec.t()]) :: {:ok, map()} | {:error, term()}
  def prepare_route_input(route, request, params, specs) do
    Enum.reduce_while(specs, {:ok, params}, fn spec, {:ok, current} ->
      if function_exported?(spec.module, :prepare_route_input, 4) do
        prepare_route_params(spec, route, request, current)
      else
        {:cont, {:ok, current}}
      end
    end)
  end

  defp prepare_route_params(spec, route, request, current) do
    result =
      PluginBoundary.invoke(
        spec.package,
        spec.module,
        :prepare_route_input,
        [route, request, current, spec.options],
        "Agent Plugin route input preparation failed"
      )

    case result do
      {:ok, params} when is_map(params) and not is_struct(params) ->
        {:cont, {:ok, params}}

      {:error, _reason} = error ->
        {:halt, error}

      other ->
        {:halt,
         PluginBoundary.invalid_callback(
           "Agent Plugin prepare_route_input/4 returned an invalid result",
           spec.package,
           spec.module,
           %{result: other}
         )}
    end
  end

  @doc false
  @spec validate_route_contract([map()], [map()]) :: :ok | {:error, term()}
  def validate_route_contract(routes, plugins) do
    case route_selector_modules(plugins) do
      [] ->
        validate_routes_without_selector(routes)

      [_selector] ->
        validate_duplicate_route_aliases(routes)

      selectors ->
        PluginBoundary.validation_error("Only one Agent Plugin can select routes", %{
          plugins: selectors
        })
    end
  end

  @doc false
  @spec directive_owner([Spec.t()], struct()) :: Spec.t() | nil
  def directive_owner(specs, %{__struct__: directive_module}) do
    Enum.find(specs, &(directive_module in &1.directive_modules))
  end

  def directive_owner(_specs, _directive), do: nil

  defp prepare_one(agent, signal, candidates, %Spec{} = spec) do
    if function_exported?(spec.module, :prepare, 2) do
      preparation = %Preparation{
        plugin: spec.package,
        agent_id: agent.id,
        agent_module: agent.module,
        agent_state: agent.state,
        signal: signal,
        plugin_state: plugin_state(agent.state, spec.state_key),
        route_candidates: candidates
      }

      PluginBoundary.invoke(
        spec.package,
        spec.module,
        :prepare,
        [preparation, spec.options],
        "Agent Plugin preparation failed"
      )
      |> validate_preparation_result(spec)
    else
      :none
    end
  end

  defp validate_preparation_result({:ok, input}, spec) do
    case Jido.Codec.Term.validate(input, [:plugin_inputs, spec.package, :prepared]) do
      :ok ->
        {:ok, input}

      {:error, path} ->
        PluginBoundary.invalid_callback(
          "Agent Plugin prepare/2 returned a non-portable input",
          spec.package,
          spec.module,
          %{code: :non_portable_term, path: path}
        )
    end
  end

  defp validate_preparation_result({:error, _reason} = error, _spec), do: error

  defp validate_preparation_result(result, spec) do
    PluginBoundary.invalid_callback(
      "Agent Plugin prepare/2 returned an invalid result",
      spec.package,
      spec.module,
      %{result: result}
    )
  end

  defp plugin_state(_state, nil), do: nil
  defp plugin_state(state, key), do: Map.get(state, key)

  defp select_with_plugin(agent, signal, inputs, %Spec{} = spec) do
    with {:ok, candidates} <- Route.matching(agent, signal.type),
         {:ok, candidates} <- require_candidates(candidates, signal.type),
         :ok <- validate_candidate_aliases(candidates) do
      package_input = Map.get(inputs, spec.package, %Input{})

      selection = %RouteSelection{
        plugin: spec.package,
        agent_id: agent.id,
        agent_module: agent.module,
        agent_state: agent.state,
        plugin_state: plugin_state(agent.state, spec.state_key),
        signal: signal,
        prepared_input: package_input.prepared,
        candidates: candidates
      }

      spec.package
      |> PluginBoundary.invoke(
        spec.module,
        :select_route,
        [selection, spec.options],
        "Agent Plugin route selection failed"
      )
      |> validate_route_selection(spec, candidates)
    end
  end

  defp require_candidates([], type),
    do:
      Jido.Error.validation_result(
        :unmatched_input,
        [:routes],
        "No route accepts this Signal type",
        %{type: type}
      )

  defp require_candidates(candidates, _type), do: {:ok, candidates}

  defp validate_candidate_aliases([_candidate]), do: :ok

  defp validate_candidate_aliases(candidates) do
    aliases = Enum.map(candidates, & &1.as)

    if Enum.all?(aliases, &(is_atom(&1) and &1 not in [nil, true, false])) and
         Enum.uniq(aliases) == aliases do
      :ok
    else
      {:error,
       PluginBoundary.execution_error(
         "Ambiguous matching routes require unique aliases",
         :core,
         %{code: :ambiguous_route_aliases, aliases: aliases}
       )}
    end
  end

  defp validate_route_selection(:default, _spec, [candidate]), do: {:ok, candidate}

  defp validate_route_selection(:default, spec, candidates) do
    {:error,
     PluginBoundary.execution_error(
       "Agent Plugin left an ambiguous route selection unresolved",
       spec.package,
       %{
         code: :ambiguous_route_selection,
         aliases: Enum.map(candidates, & &1.as)
       }
     )}
  end

  defp validate_route_selection({:ok, route_as}, spec, candidates)
       when is_atom(route_as) and route_as not in [nil, true, false] do
    case Enum.find(candidates, &(&1.as == route_as)) do
      nil ->
        {:error,
         PluginBoundary.execution_error(
           "Agent Plugin selected a route that does not match the Signal",
           spec.package,
           %{
             code: :invalid_route_selection,
             route: route_as,
             candidates: Enum.map(candidates, & &1.as)
           }
         )}

      route ->
        {:ok, route}
    end
  end

  defp validate_route_selection({:error, _reason} = error, _spec, _candidates), do: error

  defp validate_route_selection(result, spec, _candidates) do
    PluginBoundary.invalid_callback(
      "Agent Plugin select_route/2 returned an invalid result",
      spec.package,
      spec.module,
      %{result: result}
    )
  end

  defp route_selector_modules(plugins) do
    for %{provider: module} <- plugins,
        Code.ensure_loaded?(module) and function_exported?(module, :select_route, 2),
        do: module
  end

  defp validate_duplicate_route_aliases(routes) do
    routes
    |> Enum.group_by(& &1.path)
    |> Enum.reduce_while(:ok, fn
      {_path, [_route]}, :ok ->
        {:cont, :ok}

      {path, duplicates}, :ok ->
        aliases = Enum.map(duplicates, & &1.as)

        if Enum.all?(aliases, &(is_atom(&1) and &1 not in [nil, true, false])) do
          {:cont, :ok}
        else
          {:halt,
           PluginBoundary.validation_error("Duplicate routes require aliases for Plugin selection", %{
             path: path,
             aliases: aliases
           })}
        end
    end)
  end

  defp validate_routes_without_selector(routes) do
    with :ok <- Schema.unique(routes, & &1.path) do
      case Enum.find(routes, &(not is_nil(&1.as) and Schema.wildcard?(&1.path))) do
        nil ->
          :ok

        route ->
          Error.validation_result(
            :wildcard_helper,
            [:as],
            "A helper requires an exact input type",
            %{path: route.path, as: route.as}
          )
      end
    end
  end

  defp state_key_conflicts(fields, specs) do
    domain_keys = MapSet.new(Keyword.keys(fields))

    case Enum.find(specs, &MapSet.member?(domain_keys, &1.state_key)) do
      nil ->
        :ok

      spec ->
        PluginBoundary.validation_error("Plugin-owned Agent state key conflicts with the domain schema", %{
          plugin: spec.package,
          state_key: spec.state_key
        })
    end
  end
end
