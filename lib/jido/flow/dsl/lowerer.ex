defmodule Jido.Flow.DSL.Lowerer do
  @moduledoc false

  alias Jido.Error
  alias Jido.Expr
  alias Jido.Flow.{Component, Definition, Validation}
  alias Jido.Flow.Ref

  @maximum_iterations Jido.Flow.Component.maximum_iterations()

  alias Jido.Flow.DSL.{
    Choice,
    ChoiceOption,
    Handoff,
    Invoke,
    Iterate,
    MapNode,
    Otherwise,
    Output,
    Parallel,
    ParallelAction,
    Reduce,
    Scope,
    SourceMap,
    Step,
    ValueParser
  }

  @doc "Lowers Spark entities into canonical Flow attributes and source locations."
  @spec lower(map(), module(), map(), String.t()) ::
          {:ok, map(), map()} | {:error, Exception.t()}
  def lower(dsl, module, config, file) do
    entities = Spark.Dsl.Extension.get_entities(dsl, [:flow])

    with {:ok, entities, output_entity} <- split_output(entities),
         {:ok, components, sources} <- lower_components(entities, module, file),
         {:ok, output} <- lower_output(output_entity) do
      sources = SourceMap.put_entity(sources, output_entity, :output, file)

      definition_config = Map.take(config, [:name, :description, :schema, :output_schema])

      case Definition.diagnose_body(definition_config, components, output) do
        {:ok, attrs} ->
          {:ok, attrs, sources}

        {:error, [issue | _rest]} ->
          {:error, SourceMap.attach_issue(issue, sources, components)}
      end
    end
  end

  defp lower_components(entities, module, file) do
    entities
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], %{}}, fn {entity, index}, {:ok, components, sources} ->
      case lower_entity(entity, module) do
        {:ok, component} ->
          sources = SourceMap.put_entity(sources, entity, index, file)
          {:cont, {:ok, [component | components], sources}}

        {:error, error} ->
          {:halt, {:error, SourceMap.attach_entity(error, entity)}}
      end
    end)
    |> case do
      {:ok, components, sources} -> {:ok, Enum.reverse(components), sources}
      {:error, error} -> {:error, error}
    end
  end

  defp lower_entity(%Jido.Flow.DSL.Timer{} = timer, _module),
    do: component(timer, :timer, after_ms: timer.after_ms)

  defp lower_entity(%Jido.Flow.DSL.Await{} = wait, _module) do
    with {:ok, %{match: match}} <- ValueParser.parse_fields(wait, match: :value),
         do: component(wait, :await, event: wait.event, match: match)
  end

  defp lower_entity(%Jido.Flow.DSL.Selection{} = selection, _module) do
    with {:ok, options} <- Component.sequence(selection.options, &selection_option/1),
         do: component(selection, :selection, options: options)
  end

  defp lower_entity(%Step{} = step, module) do
    with {:ok, %{params: params}} <- ValueParser.parse_fields(step, params: :value) do
      step = %{step | action: await_target(step.action, module)}
      step_component(step, params)
    end
  end

  defp lower_entity(%Choice{} = choice, module) do
    with {:ok, options} <- lower_choice_options(choice.options, module),
         {:ok, fallback} <- lower_fallback(choice.fallback, module) do
      component(choice, :choice, options: options, fallback: fallback)
    end
  end

  defp lower_entity(%MapNode{} = map, module) do
    with {:ok, %{collection: collection, params: params}} <-
           ValueParser.parse_fields(map, collection: :value, params: :value) do
      component(map, :map,
        collection: collection,
        action: await_target(map.action, module),
        params: params,
        on_error: map.on_error
      )
    end
  end

  defp lower_entity(%Parallel{} = parallel, module) do
    with {:ok, actions} <- lower_parallel_actions(parallel.actions, module) do
      component(parallel, :parallel, actions: actions, on_error: parallel.on_error)
    end
  end

  defp lower_entity(%Scope{} = scope, _module) do
    with {:ok, %{params: params, condition: condition}} <-
           ValueParser.parse_fields(scope, params: {:value, %{}}, condition: {:condition, true}) do
      component(scope, :scope,
        branches: scope.branches,
        on_failure: scope.on_failure,
        params: params,
        condition: condition
      )
    end
  end

  defp lower_entity(%Reduce{} = reduce, module) do
    with {:ok, %{collection: collection, initial: initial, params: params}} <-
           ValueParser.parse_fields(reduce, collection: :value, initial: :value, params: :value) do
      component(reduce, :reduce,
        collection: collection,
        initial: initial,
        action: await_target(reduce.action, module),
        params: params
      )
    end
  end

  defp lower_entity(%Iterate{} = iterate, module) do
    with {:ok, state} <- lower_iterate_state(iterate.state),
         {:ok, %{params: params, update: update, while: condition}} <-
           ValueParser.parse_fields(iterate,
             params: :value,
             update: {:value, Ref.body_result()},
             while: {:condition, nil}
           ),
         {:ok, completion, max_iterations} <-
           normalize_termination(iterate, condition) do
      targets =
        for {key, target} <- [action: iterate.action, flow: iterate.flow],
            not is_nil(target),
            do: {key, await_target(target, module)}

      component(
        iterate,
        :iterate,
        targets ++
          [
            params: params,
            state: Map.put(state, :update, update),
            completion: completion,
            max_iterations: max_iterations
          ]
      )
    end
  end

  defp lower_entity(%Invoke{} = invoke, module) do
    with {:ok, %{params: params}} <- ValueParser.parse_fields(invoke, params: :value) do
      component(invoke, :invoke,
        decision: await_target(invoke.decision, module),
        expander: await_target(invoke.expander, module),
        params: params
      )
    end
  end

  defp lower_entity(%Handoff{} = handoff, module) do
    with {:ok, %{params: params}} <- ValueParser.parse_fields(handoff, params: :value) do
      component(handoff, :handoff,
        selector: await_target(handoff.selector, module),
        params: params
      )
    end
  end

  defp selection_option(%Jido.Flow.DSL.TimerOption{} = timer) do
    {:ok, %{kind: :timer, name: timer.name, after_ms: timer.after_ms}}
  end

  defp selection_option(%Jido.Flow.DSL.AwaitOption{} = wait) do
    with {:ok, %{match: match}} <- ValueParser.parse_fields(wait, match: :value),
         do: {:ok, %{kind: :await, name: wait.name, event: wait.event, match: match}}
  end

  defp lower_output(nil), do: {:error, Validation.output_required_error()}

  defp lower_output(%Output{} = output) do
    with {:ok, %{value: value}} <- ValueParser.parse_fields(output, value: :value) do
      {:ok, value}
    end
  end

  defp await_target(target, module) when is_atom(target) and not is_nil(target) and target != module do
    # A soft wait can release a valid target during parallel compilation.
    Code.ensure_compiled!(target)
  rescue
    # Leave missing targets to normal validation so it can report the source location.
    ArgumentError -> target
  end

  defp await_target(target, _module), do: target

  defp step_component(step, params) do
    with {:module, _module} <- Code.ensure_compiled(step.action),
         {:ok, kind} <- Jido.Instruction.target_kind(step.action) do
      if kind == :action,
        do: component(step, :step, action: step.action, params: params),
        else: component(step, :subflow, flow: step.action, params: params)
    else
      {:error, error} when is_exception(error) ->
        details = error |> Map.get(:details, %{}) |> Map.put(:cause, error.__struct__)
        {:error, Error.validation_error(Exception.message(error), details)}

      {:error, reason} ->
        {:error,
         Error.validation_error("step action module could not be compiled", %{
           action: step.action,
           reason: reason
         })}
    end
  end

  defp lower_choice_options([], _module) do
    {:error, Error.validation_error("choice must declare at least one option")}
  end

  defp lower_choice_options(options, module) do
    options
    |> Enum.reduce_while({:ok, []}, fn %ChoiceOption{} = option, {:ok, lowered} ->
      case ValueParser.parse_fields(option, condition: :condition, params: :value) do
        {:ok, %{condition: condition, params: params}} ->
          value = %{
            name: option.name,
            condition: condition,
            action: await_target(option.action, module),
            params: params
          }

          {:cont, {:ok, [value | lowered]}}

        {:error, error} ->
          {:halt, {:error, error}}
      end
    end)
    |> reverse_ok()
  end

  defp lower_fallback(%Otherwise{} = fallback, module) do
    with {:ok, %{params: params}} <- ValueParser.parse_fields(fallback, params: :value) do
      {:ok, %{action: await_target(fallback.action, module), params: params}}
    end
  end

  defp lower_fallback(nil, _module), do: {:error, Error.validation_error("choice must declare otherwise")}

  defp lower_parallel_actions([], _module) do
    {:error, Error.validation_error("parallel must declare at least one Action")}
  end

  defp lower_parallel_actions(actions, module) do
    actions
    |> Enum.reduce_while({:ok, []}, fn %ParallelAction{} = action, {:ok, lowered} ->
      case ValueParser.parse_fields(action, params: :value) do
        {:ok, %{params: params}} ->
          value = %{name: action.name, action: await_target(action.action, module), params: params}
          {:cont, {:ok, [value | lowered]}}

        {:error, error} ->
          {:halt, {:error, SourceMap.attach_entity(error, action)}}
      end
    end)
    |> reverse_ok()
  end

  defp lower_iterate_state(nil) do
    {:error, Error.validation_error("iterate must declare one state")}
  end

  defp lower_iterate_state(state) do
    with {:ok, %{initial: initial}} <- ValueParser.parse_fields(state, initial: :value) do
      {:ok, %{schema: state.schema, initial: initial}}
    end
  end

  defp normalize_termination(iterate, while_condition) do
    termination(while_condition, iterate.repeat, iterate.max_iterations)
  end

  defp termination(condition, nil, maximum) when not is_nil(condition) and maximum in 1..@maximum_iterations do
    {:ok, Expr.new!(:not, [condition]), maximum}
  end

  defp termination(nil, count, nil) when count in 1..@maximum_iterations do
    {:ok, Expr.new!(:>=, [Ref.iteration_index(), count]), count}
  end

  defp termination(condition, nil, _maximum) when not is_nil(condition) do
    {:error, Error.validation_error("iterate max_iterations must be an integer from 1 to #{@maximum_iterations}")}
  end

  defp termination(nil, count, nil) when not is_nil(count) do
    {:error, Error.validation_error("iterate repeat must be an integer from 1 to #{@maximum_iterations}")}
  end

  defp termination(nil, _count, maximum) when not is_nil(maximum) do
    {:error, Error.validation_error("iterate repeat must not set max_iterations")}
  end

  defp termination(_condition, _count, _maximum) do
    {:error, Error.validation_error("iterate requires exactly one of while or repeat")}
  end

  defp split_output(entities) do
    case Enum.split_while(entities, &(not match?(%Output{}, &1))) do
      {components, []} ->
        {:ok, components, nil}

      {components, [output]} ->
        {:ok, components, output}

      {_components, [output | _rest]} ->
        error = Error.validation_error("output must be the final Flow declaration")
        {:error, SourceMap.attach_entity(error, output)}
    end
  end

  defp reverse_ok({:ok, values}), do: {:ok, Enum.reverse(values)}
  defp reverse_ok({:error, error}), do: {:error, error}

  defp component(entity, kind, fields) do
    attrs = entity |> Map.take([:name, :needs, :meta]) |> Map.merge(Map.new(fields))
    {:ok, Component.authoring(Map.put(attrs, :kind, kind))}
  end
end
