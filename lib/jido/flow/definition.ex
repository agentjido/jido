defmodule Jido.Flow.Definition do
  @moduledoc false

  alias Jido.Instruction.Config
  alias Jido.Error
  alias Jido.Error.ValidationError
  alias Jido.Flow.{Component, Graph, Ref, Validation, Value}

  @keys [:name, :description, :schema, :output_schema, :components, :output]
  @type call :: Component.call()
  @type condition :: boolean() | Ref.t() | Jido.Expr.t()
  @type choice_option :: %{name: String.t(), condition: condition(), call: call()}
  @type component_node :: map()
  @type components :: %{optional(String.t()) => component_node()}
  @type named_component :: {String.t(), component_node()}
  @typedoc false
  @type issue :: Validation.issue()

  @doc false
  @spec validate(term()) :: {:ok, map()} | {:error, Exception.t()}
  def validate(attrs), do: first_error(diagnose(attrs))

  @doc false
  @spec prepare_canonical(map()) :: {:ok, map(), Graph.analysis()} | {:error, Exception.t()}
  def prepare_canonical(attrs), do: first_error(diagnose(attrs, :canonical))

  @doc false
  @spec diagnose(term()) :: {:ok, map()} | {:error, [issue()]}
  def diagnose(attrs), do: without_analysis(diagnose(attrs, :authoring))

  @doc false
  @spec diagnose_lowered(map()) :: {:ok, map()} | {:error, [issue()]}
  def diagnose_lowered(attrs), do: without_analysis(diagnose(attrs, :lowered))

  @doc false
  @spec diagnose_body(map(), term(), term()) :: {:ok, map()} | {:error, [issue()]}
  def diagnose_body(config, components, output) do
    attrs = %{components: components, output: output}
    without_analysis(diagnose_fields(attrs, body_fields(:lowered), :lowered, config, []))
  end

  defp diagnose(%{} = attrs, mode) when not is_struct(attrs) do
    unknown =
      case known_keys(attrs) do
        :ok -> []
        {:error, error} -> [error]
      end

    fields =
      [
        name: &Config.flow_name/1,
        description: &Config.description/1,
        schema: &Config.schema(&1, "schema"),
        output_schema: &Config.schema(&1, "output_schema")
      ] ++ body_fields(mode)

    diagnose_fields(attrs, fields, mode, %{}, unknown)
  end

  defp diagnose(_attrs, _mode),
    do: {:error, [issue(Error.validation_error("flow definition must be a map"))]}

  defp body_fields(mode) do
    [
      components: &components(&1, mode),
      output: &output(&1, mode)
    ]
  end

  # Each validator returns errors with paths relative to its field.
  defp diagnose_fields(attrs, fields, mode, initial, unknown) do
    {values, rev_errors} =
      Enum.reduce(fields, {initial, Enum.reverse(unknown)}, fn {field, validator}, {values, rev_errors} ->
        result =
          case Map.get(attrs, field) do
            %ValidationError{details: %{flow_field_errors: errors}} -> Component.carried_errors(errors)
            value -> validator.(value)
          end

        case result do
          {:ok, value} ->
            {Map.put(values, field, value), rev_errors}

          {:error, nested} ->
            {values, Enum.reduce(List.wrap(nested), rev_errors, &[Error.prefix_path(&1, [field]) | &2])}
        end
      end)

    case {rev_errors, Enum.find(Keyword.keys(fields), &(not is_map_key(values, &1)))} do
      {[], nil} ->
        config = Map.take(values, [:name, :description, :schema, :output_schema])

        case canonical_config(attrs, config, mode) do
          :ok -> diagnose_normalized(Map.put(config, :output, values.output), values.components, mode)
          {:error, error} -> {:error, [issue(error)]}
        end

      {[], field} ->
        # A carried error list was empty, so no error names the absent field.
        {:error, [issue(Error.validation_error("Flow field is invalid", %{path: [field]}))]}

      {rev_errors, _field} ->
        # Graph validation reports a missing output. It does not run after a field error.
        rev_errors =
          if Map.get(values, :output, :__unavailable__) == nil,
            do: [Validation.output_required_error() | rev_errors],
            else: rev_errors

        {:error, rev_errors |> Enum.reverse() |> Enum.map(&issue/1)}
    end
  end

  # Canonical components are a map, so a path names the component. Authored
  # components are a list, so a path gives the index.
  defp diagnose_normalized(attrs, components, mode) do
    locate = if mode == :canonical, do: :name, else: :index

    with {:ok, analysis} <- Validation.validate_graph(components, attrs.output, locate) do
      {:ok, Map.put(attrs, :components, Map.new(components)), analysis}
    end
  end

  @doc false
  @spec component(term()) :: {:ok, named_component()} | {:error, Exception.t()}
  def component(attrs) do
    case attrs |> Component.diagnose() |> with_inline_flows() do
      {:ok, value} -> {:ok, value}
      {:error, [error | _]} -> {:error, error}
    end
  end

  @doc false
  @spec name(term()) :: {:ok, String.t()} | {:error, Exception.t()}
  def name(value) when is_atom(value) and not is_nil(value), do: name(Atom.to_string(value))

  def name(value) do
    case Config.validate_name(value) do
      :ok -> {:ok, value}
      {:error, message} -> {:error, Error.validation_error(message)}
    end
  end

  @doc false
  @spec invalid_subject(term()) :: {:error, Exception.t()}
  def invalid_subject(value),
    do: {:error, Error.validation_error("expected a Jido.Flow artifact", %{value: value})}

  @doc false
  @spec to_definition(components()) :: [map()]
  def to_definition(components),
    do: components |> Graph.canonical_components() |> Enum.map(&component_to_definition/1)

  @doc false
  @spec component_to_definition(named_component()) :: map()
  def component_to_definition({name, node}), do: Map.put(node, :name, name)

  defp components(%{} = values, :canonical) when not is_struct(values) do
    values
    |> Enum.sort_by(fn {name, _} -> :erlang.term_to_binary(name) end)
    |> parse_components(:canonical)
  end

  defp components(values, mode) when is_list(values) and mode in [:authoring, :lowered] do
    if List.improper?(values),
      do: {:error, Error.validation_error("flow components must be a proper list")},
      else: parse_components(values, mode)
  end

  defp components(_values, :canonical),
    do: {:error, Error.validation_error("Flow components must be a canonical component map")}

  defp components(_values, _mode),
    do: {:error, Error.validation_error("flow components must be a list")}

  defp parse_components([], _mode),
    do: {:error, Error.validation_error("Flow must declare at least one component")}

  defp parse_components(entries, :canonical) do
    entries
    |> Enum.map(fn {name, _node} = entry -> {entry, name} end)
    |> Component.locate(&(&1 |> canonical_component() |> with_inline_flows()))
  end

  defp parse_components(values, mode),
    do: Component.sequence(values, &(&1 |> Component.diagnose(mode) |> with_inline_flows()))

  defp canonical_component({_name, %{name: _}}) do
    {:error,
     [
       Error.validation_error("canonical component name belongs in the components key", %{
         path: [:name]
       })
     ]}
  end

  defp canonical_component({name, node}) when is_map(node) and not is_struct(node),
    do: Component.diagnose(Map.put(node, :name, name), :canonical)

  defp canonical_component({_name, _node}), do: Component.diagnose(nil, :canonical)

  # A Scope holds complete Flow values. Each one must be a valid Flow, or the
  # parent cannot be ordered, identified, or compiled.
  defp with_inline_flows({:ok, {_name, node}} = component) do
    case inline_flow_errors(node) do
      [] -> component
      errors -> {:error, errors}
    end
  end

  defp with_inline_flows(error), do: error

  defp inline_flow_errors(%{kind: :scope, branches: branches, on_failure: on_failure}) do
    branch_errors =
      branches
      |> Enum.with_index()
      |> Enum.flat_map(fn {flow, index} -> inline_flow_errors(flow, [:branches, index]) end)

    branch_errors ++ if(on_failure, do: inline_flow_errors(on_failure, [:on_failure]), else: [])
  end

  defp inline_flow_errors(_node), do: []

  defp inline_flow_errors(flow, path) do
    case diagnose(Map.from_struct(flow), :canonical) do
      {:ok, _attrs, _analysis} -> []
      {:error, issues} -> Enum.map(issues, &Error.prefix_path(located(&1), path))
    end
  end

  defp output(output, mode) when mode in [:authoring, :lowered], do: Value.prepare(output)

  defp output(output, :canonical) do
    with :ok <- Value.validate(output), do: {:ok, output}
  end

  defp canonical_config(_attrs, _config, mode) when mode in [:authoring, :lowered], do: :ok

  defp canonical_config(attrs, config, :canonical) do
    case Enum.find(
           [:name, :description, :schema, :output_schema],
           &(Map.get(attrs, &1, :__missing__) != config[&1])
         ) do
      nil ->
        :ok

      field ->
        {:error,
         Error.validation_error("Flow artifact contains non-canonical data", %{
           path: [field],
           field: field,
           reason: :non_canonical
         })}
    end
  end

  defp known_keys(attrs) do
    case Map.keys(attrs) -- @keys do
      [] ->
        :ok

      keys ->
        key = Enum.min_by(keys, &:erlang.term_to_binary/1)

        {:error,
         Error.validation_error("unknown Flow configuration key: #{inspect(key)}", %{
           key: key,
           path: [key]
         })}
    end
  end

  defp first_error({:ok, value}), do: {:ok, value}
  defp first_error({:ok, value, analysis}), do: {:ok, value, analysis}
  defp first_error({:error, [issue | _]}), do: {:error, located(issue)}

  defp located(%{error: error, location: location}),
    do: %{error | details: Map.put(error.details, :path, location)}

  defp issue(error),
    do: %{kind: :definition, error: error, location: Map.get(error.details, :path, [])}

  defp without_analysis({:ok, value, _analysis}), do: {:ok, value}
  defp without_analysis({:error, issues}), do: {:error, issues}
end
