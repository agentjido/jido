defmodule Jido.Flow.Validation do
  @moduledoc false

  alias Jido.Error
  alias Jido.Flow.{Component, Graph, Ref, Value}
  alias Jido.Instruction

  @type issue :: %{kind: atom(), error: Exception.t(), location: list()}

  @doc false
  @spec output_required_error() :: Exception.t()
  def output_required_error,
    do: Error.validation_error("Flow output is required", %{path: [:output]})

  @doc """
  Validates the component graph and its output.

  `locate` selects the component key in each error path: the list `:index`
  for authored components, or the `:name` for a canonical component map.
  """
  @spec validate_graph([Graph.named_component()], Value.t(), :index | :name) ::
          {:ok, Graph.analysis()} | {:error, [issue()]}
  def validate_graph(named_components, output, locate \\ :index) do
    entries =
      named_components
      |> Enum.with_index()
      |> Enum.map(fn {{name, node}, index} ->
        %{
          name: name,
          node: node,
          key: if(locate == :name, do: name, else: index),
          dependencies: Graph.dependency_info(node)
        }
      end)

    {known, duplicates} = duplicate_name_issues(entries)
    references = unknown_dependency_issues(entries, output, known)

    {analysis, issues} =
      case duplicates ++ references do
        [] ->
          info = Map.new(entries, &{&1.name, &1.dependencies})
          analysis = Graph.analyze(Map.new(named_components), info)
          {analysis, graph_issues(analysis, entries, output)}

        issues ->
          {nil, issues}
      end

    case output_issues(output) ++ issues do
      [] -> {:ok, analysis}
      issues -> {:error, issues}
    end
  end

  defp graph_issues(%{remaining: [], terminals: terminals}, entries, output),
    do: handoff_issues(entries, output, terminals)

  defp graph_issues(%{remaining: names}, _entries, _output) do
    error = Error.validation_error("flow dependency graph contains a cycle", %{components: names})
    [issue(:cycle, error, [:components])]
  end

  @doc false
  @spec validate_component_targets(
          [Graph.named_component()],
          list(),
          map(),
          (term(), list(), map() -> {:ok, map()} | {:error, Exception.t()})
        ) :: {:ok, map()} | {:error, Exception.t()}
  def validate_component_targets(components, module_stack, children, prepare_child) do
    components
    |> Enum.reduce_while({:ok, children}, fn {name, component}, {:ok, children} ->
      case validate_component_target(
             name,
             component,
             module_stack,
             children,
             prepare_child
           ) do
        {:ok, children} -> {:cont, {:ok, children}}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp validate_component_target(
         name,
         %{kind: kind, call: %{kind: :flow} = call},
         module_stack,
         children,
         prepare_child
       )
       when kind in [:call, :iterate, :reduce] do
    with {:ok, instruction} <- resolve_target(call, :flow, name),
         :ok <- reject_recursive_flow(instruction.target, module_stack),
         {:ok, children} <- prepare_child.(instruction.target, module_stack, children) do
      {:ok, children}
    else
      {:error, error} -> {:error, target_error(error, name, :flow)}
    end
  end

  defp validate_component_target(
         name,
         %{kind: :scope} = component,
         module_stack,
         children,
         prepare_child
       ) do
    component
    |> Component.flow_targets()
    |> Enum.reduce_while({:ok, children}, fn target, {:ok, acc} ->
      case prepare_child.(target, module_stack, acc) do
        {:ok, prepared} -> {:cont, {:ok, prepared}}
        {:error, error} -> {:halt, {:error, target_error(error, name, :scope)}}
      end
    end)
  end

  defp validate_component_target(
         name,
         component,
         _module_stack,
         children,
         _prepare_child
       ) do
    component
    |> Component.calls()
    |> Enum.reduce_while({:ok, children}, fn {role, call, _params}, {:ok, children} ->
      field = validation_field(component, role)

      case resolve_target(call, :action, name) do
        {:ok, _instruction} -> {:cont, {:ok, children}}
        {:error, error} -> {:halt, {:error, target_error(error, name, field)}}
      end
    end)
  end

  defp resolve_target(call, expected, component) do
    case Instruction.new(kind: call.kind, target: call.target) do
      {:ok, %Instruction{kind: ^expected} = instruction} ->
        with :ok <- Instruction.validate_resolved(instruction), do: {:ok, instruction}

      {:error, %{details: %{actual: actual}}}
      when actual in [:action, :flow] ->
        {:error,
         Error.validation_error("Flow component has the wrong target kind", %{
           component: component,
           expected: expected,
           actual: actual
         })}

      {:error, error} ->
        {:error, error}
    end
  end

  defp reject_recursive_flow(identity, module_stack) do
    if identity in module_stack do
      {:error,
       Error.validation_error("recursive nested Flow cycle", %{
         flow: identity,
         module_stack: Enum.reverse([identity | module_stack])
       })}
    else
      :ok
    end
  end

  defp target_error(error, component, field) do
    details =
      error
      |> Map.get(:details, %{})
      |> Map.merge(%{component: component, field: field, cause: error.__struct__})

    tagged = Error.validation_error(Exception.message(error), details)

    case Map.get(error, :stacktrace) do
      nil -> tagged
      stacktrace -> %{tagged | stacktrace: stacktrace}
    end
  end

  defp validation_field(%{kind: kind}, _role) when kind in [:call, :map, :reduce, :iterate],
    do: :action

  defp validation_field(_component, role), do: role

  defp output_issues(nil), do: [issue(:output_required, output_required_error(), [:output])]

  defp output_issues(_output), do: []

  defp duplicate_name_issues(entries) do
    {known, issues} =
      Enum.reduce(entries, {MapSet.new(), []}, fn %{name: name, key: key}, {known, issues} ->
        if MapSet.member?(known, name) do
          error = Error.validation_error("duplicate component name", %{name: name})
          {known, [issue(:duplicate_name, error, [:components, key, :name]) | issues]}
        else
          {MapSet.put(known, name), issues}
        end
      end)

    {known, Enum.reverse(issues)}
  end

  defp unknown_dependency_issues(entries, output, known) do
    output_issues = unknown_refs(Value.result_refs(output), known, :output, [:output])

    component_issues =
      Enum.flat_map(entries, fn %{name: name, key: key, dependencies: deps} ->
        unknown_refs(deps.needs ++ deps.references, known, name, [:components, key])
      end)

    output_issues ++ component_issues
  end

  defp unknown_refs(names, known, owner, location) do
    names
    |> Enum.uniq()
    |> Enum.reject(&MapSet.member?(known, &1))
    |> Enum.map(fn name ->
      error =
        Error.validation_error("Flow reference points to an unknown component", %{
          owner: owner,
          component: name
        })

      issue(:unknown_dependency, error, location)
    end)
  end

  defp handoff_issues(entries, output, terminals) do
    handoffs = Enum.filter(entries, &(&1.node.kind == :handoff))

    errors =
      case handoffs do
        [] ->
          []

        [%{name: name, key: key}] ->
          handoff_sink_errors(terminals, name, key) ++ handoff_output_errors(output, name)

        [_first, %{name: name, key: key} | _rest] ->
          [
            Error.validation_error("Flow can contain only one Handoff component", %{
              component: name,
              components: Enum.map(handoffs, & &1.name),
              path: [:components, key]
            })
          ]
      end

    Enum.map(errors, &issue(:handoff, &1, &1.details.path))
  end

  defp handoff_sink_errors(sinks, handoff_name, handoff_key) do
    if sinks == [handoff_name] do
      []
    else
      [
        Error.validation_error("Handoff must be the final component in the Flow", %{
          component: handoff_name,
          handoff: handoff_name,
          terminal_components: sinks,
          path: [:components, handoff_key]
        })
      ]
    end
  end

  defp handoff_output_errors(%Ref{source: :result, component: name, path: []}, name), do: []

  defp handoff_output_errors(_output, name) do
    [
      Error.validation_error("Flow output must be the complete Handoff result", %{
        handoff: name,
        path: [:output]
      })
    ]
  end

  defp issue(kind, error, location), do: %{kind: kind, error: error, location: location}
end
