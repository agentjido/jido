defmodule Jido.Flow.Component do
  @moduledoc false

  alias Jido.Error
  alias Jido.Error.ValidationError
  alias Jido.Flow.Value
  alias Jido.Instruction.Config

  @common [name: :name, needs: :needs, meta: :meta]
  @fields %{
    wait: [options: :wait_options],
    call: [call: {:call, [:action, :flow], :flow}],
    choice: [options: :options, fallback: {:call, [:action], :flow}],
    map: [
      collection: {:value, :map_collection},
      call: {:call, [:action], :map_params},
      on_error: :on_error
    ],
    parallel: [actions: :parallel_actions, on_error: :on_error],
    scope: [
      branches: :scope_branches,
      on_failure: :optional_flow,
      condition: {:condition, :flow},
      params: {:params, :flow}
    ],
    reduce: [
      collection: {:value, :reduce_collection},
      initial: {:value, :reduce_initial},
      call: {:call, [:action, :flow], :reduce_params}
    ],
    iterate: [
      call: {:call, [:action, :flow], :iterate_params},
      state: :state,
      completion: {:condition, :iterate_completion},
      max_iterations: :maximum_iterations
    ],
    invoke: [decision: {:call, [:action], :flow}, expander: {:target, [:action]}],
    handoff: [selector: {:call, [:action], :flow}]
  }
  @wait_option [name: :name, event: :event, match: {:value, :flow}, after_ms: :delay]
  @option [name: :name, condition: {:condition, :flow}, call: {:call, [:action], :flow}]
  @parallel_action [name: :name, call: {:call, [:action], :flow}]
  @state [schema: :schema, initial: {:value, :iterate_initial}, update: {:value, :iterate_update}]
  @maximum_iterations 10_000

  @type call :: %{kind: Jido.Instruction.kind(), target: module() | Jido.Flow.t(), params: Value.t()}
  @type target :: %{kind: Jido.Instruction.kind(), target: module()}
  @type component_node :: map()
  @type mode :: :authoring | :lowered | :canonical

  @doc false
  @spec maximum_iterations() :: pos_integer()
  def maximum_iterations, do: @maximum_iterations

  @doc false
  @spec field_error([Exception.t()]) :: ValidationError.t()
  def field_error(errors),
    do: Error.validation_error("Flow field validation failed", flow_field_errors: errors)

  @doc false
  @spec stored_field_error([Exception.t()]) :: ValidationError.t()
  def stored_field_error(errors) do
    errors =
      Enum.map(errors, fn error ->
        path = Map.get(error.details, :path, [])
        details = Map.merge(error.details, %{source_path: path, path: []})
        %{error | details: details} |> Map.replace(:path, [])
      end)

    field_error(errors)
  end

  @doc false
  @spec carried_errors(term()) :: {:error, [Exception.t()]}
  def carried_errors(errors) do
    if is_list(errors) and not List.improper?(errors) and Enum.all?(errors, &field_error?/1),
      do: {:error, errors},
      else: failure("Flow field is invalid")
  end

  defp field_error?(error), do: is_exception(error) and is_map(Map.get(error, :details))

  @doc false
  @spec kinds() :: [atom()]
  def kinds, do: Map.keys(@fields)

  @doc false
  @spec fields(atom()) :: keyword() | nil
  def fields(kind), do: Map.get(@fields, kind)

  @doc false
  @spec common_fields() :: keyword()
  def common_fields, do: @common

  @doc false
  @spec option_fields() :: keyword()
  def option_fields, do: @option

  @doc false
  @spec parallel_action_fields() :: keyword()
  def parallel_action_fields, do: @parallel_action

  @doc false
  @spec wait_option_fields() :: keyword()
  def wait_option_fields, do: @wait_option

  @doc false
  @spec entry_fields(:wait_options | :options | :parallel_actions) :: keyword()
  def entry_fields(:wait_options), do: wait_option_fields()
  def entry_fields(:options), do: option_fields()
  def entry_fields(:parallel_actions), do: parallel_action_fields()

  @doc false
  @spec state_fields() :: keyword()
  def state_fields, do: @state

  @doc false
  @spec calls(component_node()) :: [{atom() | String.t(), target() | call(), Value.t() | nil}]
  def calls(%{kind: :wait}), do: []
  def calls(%{kind: :scope}), do: []

  def calls(%{kind: :choice, options: options, fallback: fallback}) do
    Enum.map(options, &{&1.name, &1.call, &1.call.params}) ++
      [{:fallback, fallback, fallback.params}]
  end

  def calls(%{kind: kind, call: call}) when kind in [:call, :map, :reduce, :iterate],
    do: [{kind, call, call.params}]

  def calls(%{kind: :parallel, actions: actions}),
    do: Enum.map(actions, &{&1.name, &1.call, &1.call.params})

  def calls(%{kind: :invoke, decision: decision, expander: expander}),
    do: [{:decision, decision, decision.params}, {:expander, expander, nil}]

  def calls(%{kind: :handoff, selector: selector}),
    do: [{:selector, selector, selector.params}]

  @doc false
  @spec executable_targets(component_node()) :: [{Jido.Instruction.kind(), module() | Jido.Flow.t()}]
  def executable_targets(%{kind: :scope} = node), do: Enum.map(inline_flows(node), &{:flow, &1})
  def executable_targets(node), do: for({_, call, _} <- calls(node), do: {call.kind, call.target})

  @doc false
  @spec values(component_node()) :: [Value.t()]
  def values(node), do: Enum.map(value_sites(node), &elem(&1, 1))

  @doc false
  @spec value_sites(component_node()) :: [{[atom() | non_neg_integer()], Value.t()}]
  def value_sites(%{kind: :wait, options: options}),
    do: Enum.with_index(options, fn option, index -> {[:options, index, :match], option.match} end)

  def value_sites(%{kind: :call, call: call}), do: [{[:call, :params], call.params}]

  def value_sites(%{kind: :scope, condition: condition, params: params}),
    do: [{[:condition], condition}, {[:params], params}]

  def value_sites(%{kind: :choice, options: options, fallback: fallback}) do
    sites =
      Enum.flat_map(Enum.with_index(options), fn {option, index} ->
        [
          {[:options, index, :condition], option.condition},
          {[:options, index, :call, :params], option.call.params}
        ]
      end)

    sites ++ [{[:fallback, :params], fallback.params}]
  end

  def value_sites(%{kind: :map, collection: collection, call: call}),
    do: [{[:collection], collection}, {[:call, :params], call.params}]

  def value_sites(%{kind: :parallel, actions: actions}),
    do: Enum.with_index(actions, fn action, index -> {[:actions, index, :call, :params], action.call.params} end)

  def value_sites(%{kind: :reduce, collection: collection, initial: initial, call: call}),
    do: [{[:collection], collection}, {[:initial], initial}, {[:call, :params], call.params}]

  def value_sites(%{kind: :iterate, call: call, state: state, completion: completion}),
    do: [
      {[:call, :params], call.params},
      {[:state, :initial], state.initial},
      {[:state, :update], state.update},
      {[:completion], completion}
    ]

  def value_sites(%{kind: :invoke, decision: decision}), do: [{[:decision, :params], decision.params}]
  def value_sites(%{kind: :handoff, selector: selector}), do: [{[:selector, :params], selector.params}]

  @doc false
  @spec flow_targets(map()) :: [term()]
  def flow_targets(%{call: %{kind: :flow, target: target}}), do: [target]
  def flow_targets(component), do: inline_flows(component)

  @doc false
  @spec inline_flows(map()) :: [term()]
  def inline_flows(%{kind: :scope, branches: branches, on_failure: on_failure}),
    do: branches ++ List.wrap(on_failure)

  def inline_flows(_component), do: []

  @doc false
  @spec diagnose(term(), mode()) :: {:ok, {String.t(), map()}} | {:error, [Exception.t()]}
  def diagnose(attrs, mode \\ :authoring)

  def diagnose(%ValidationError{details: %{flow_field_errors: errors}}, _mode),
    do: carried_errors(errors)

  def diagnose(%{} = attrs, :authoring) when not is_struct(attrs),
    do: diagnose(authoring(attrs), :lowered)

  def diagnose(%{} = attrs, mode) when not is_struct(attrs) do
    case fields(Map.get(attrs, :kind)) do
      nil ->
        {:error, [Error.validation_error("expected a supported Flow component kind", %{value: attrs})]}

      fields ->
        case record(attrs, @common ++ fields, mode, [:kind]) do
          {:ok, values} ->
            {:ok, {values.name, values |> Map.delete(:name) |> Map.put(:kind, attrs.kind)}}

          error ->
            error
        end
    end
  end

  def diagnose(value, _mode),
    do: {:error, [Error.validation_error("expected a Flow component map", %{value: value})]}

  defp option(attrs, mode), do: record(attrs, @option, mode)

  defp state(attrs, mode), do: record(attrs, @state, mode)

  @doc false
  @spec authoring(map()) :: map() | ValidationError.t()
  def authoring(%{kind: kind, options: _}) when kind in [:timer, :await],
    do: field_error(unknown_fields(%{options: nil}, []))

  def authoring(%{kind: kind} = attrs) when kind in [:timer, :await] do
    case wait_option(Map.take(attrs, [:kind, :name, :event, :match, :after_ms])) do
      %ValidationError{details: %{flow_field_errors: _errors}} = error ->
        error

      option ->
        attrs
        |> Map.drop([:event, :match, :after_ms])
        |> Map.put(:kind, :wait)
        |> Map.put(:options, [option])
    end
  end

  def authoring(%{kind: :selection} = attrs),
    do: attrs |> Map.put(:kind, :wait) |> map_items(:options, &wait_option/1)

  def authoring(%{kind: :call}) do
    field_error([
      Error.validation_error("data authoring uses :step or :subflow for a call", %{
        path: [:kind]
      })
    ])
  end

  def authoring(%{call: _}), do: unknown_call_field()

  def authoring(%{kind: :step} = attrs),
    do: attrs |> authoring_call(:action) |> Map.put(:kind, :call)

  def authoring(%{kind: :subflow} = attrs),
    do: attrs |> authoring_call(:flow) |> Map.put(:kind, :call)

  def authoring(%{kind: :iterate} = attrs) do
    case Map.keys(Map.take(attrs, [:action, :flow])) do
      [kind] -> attrs |> default_iterate_update(kind) |> authoring_call(kind)
      _ -> field_error([Error.validation_error("iterate requires exactly one of action or flow")])
    end
  end

  def authoring(%{kind: :reduce, flow: _} = attrs), do: authoring_call(attrs, :flow)

  def authoring(%{kind: kind} = attrs) when kind in [:map, :reduce] do
    authoring_call(attrs)
  end

  def authoring(%{kind: :parallel} = attrs),
    do: attrs |> Map.put_new(:actions, nil) |> map_items(:actions, &authoring_call/1)

  def authoring(%{kind: :choice} = attrs) do
    attrs
    |> Map.put_new(:options, nil)
    |> map_items(:options, &authoring_call/1)
    |> Map.update(:fallback, nil, &authoring_target_call/1)
  end

  def authoring(%{kind: :scope} = attrs), do: Map.put_new(attrs, :condition, true)

  def authoring(%{kind: :invoke} = attrs) do
    attrs
    |> Map.delete(:params)
    |> Map.put(:decision, call_record(attrs, :decision, :action))
    |> Map.put(:expander, %{kind: :action, target: Map.get(attrs, :expander)})
  end

  def authoring(%{kind: :handoff} = attrs),
    do: attrs |> Map.delete(:params) |> Map.put(:selector, call_record(attrs, :selector, :action))

  def authoring(attrs), do: attrs

  defp wait_option(%{kind: kind} = attrs) when kind in [:timer, :await] do
    valid? =
      case kind do
        :timer ->
          Map.has_key?(attrs, :after_ms) and not Map.has_key?(attrs, :event) and
            not Map.has_key?(attrs, :match)

        :await ->
          Map.has_key?(attrs, :event) and not Map.has_key?(attrs, :after_ms)
      end

    if valid?,
      do:
        attrs
        |> Map.delete(:kind)
        |> Map.put_new(:event, nil)
        |> Map.put_new(:match, %{})
        |> Map.put_new(:after_ms, nil),
      else:
        field_error([
          Error.validation_error("wait fields do not match the declared kind", %{kind: kind})
        ])
  end

  defp wait_option(other), do: other

  defp default_iterate_update(%{state: %{} = state} = attrs, :flow) when not is_struct(state),
    do: %{attrs | state: Map.put_new(state, :update, Jido.Flow.Ref.body_result())}

  defp default_iterate_update(attrs, _kind), do: attrs

  defp authoring_call(%{call: _}), do: unknown_call_field()

  defp authoring_call(%{} = attrs) when not is_struct(attrs), do: authoring_call(attrs, :action)
  defp authoring_call(attrs), do: attrs

  defp authoring_call(attrs, kind),
    do: attrs |> Map.drop([kind, :params]) |> Map.put(:call, call_record(attrs, kind, kind))

  defp call_record(attrs, field, kind),
    do: %{kind: kind, target: Map.get(attrs, field), params: Map.get(attrs, :params, %{})}

  defp map_items(attrs, field, fun) do
    case attrs do
      %{^field => [_ | _] = items} ->
        if List.improper?(items), do: attrs, else: %{attrs | field => Enum.map(items, fun)}

      _ ->
        attrs
    end
  end

  defp authoring_target_call(%{} = attrs) when not is_struct(attrs) do
    case unknown_fields(attrs, [:action, :params]) do
      [] ->
        attrs
        |> Map.delete(:action)
        |> Map.put(:kind, :action)
        |> Map.put(:target, Map.get(attrs, :action))

      errors ->
        field_error(errors)
    end
  end

  defp authoring_target_call(attrs), do: attrs

  defp unknown_call_field,
    do: field_error(unknown_fields(%{call: nil}, []))

  defp record(attrs, fields, mode, extra \\ [])

  defp record(
         %ValidationError{details: %{flow_field_errors: errors}},
         _fields,
         _mode,
         _extra
       ),
       do: carried_errors(errors)

  defp record(%{} = attrs, fields, mode, extra) when not is_struct(attrs) do
    allowed = Keyword.keys(fields) ++ extra

    rev_errors = attrs |> unknown_fields(allowed) |> Enum.reverse()

    {values, rev_errors} =
      Enum.reduce(fields, {%{}, rev_errors}, fn {field, type}, {values, rev_errors} ->
        case validate(type, field_value(attrs, field, mode), mode) do
          {:ok, value} ->
            {Map.put(values, field, value), rev_errors}

          {:error, nested} ->
            rev_errors =
              Enum.reduce(List.wrap(nested), rev_errors, fn error, acc ->
                [Error.prefix_path(error, [field]) | acc]
              end)

            {values, rev_errors}
        end
      end)

    # A carried error list can be empty when a sibling field reports the cause.
    # A record with no error must still hold every field.
    case {rev_errors, Enum.find(Keyword.keys(fields), &(not is_map_key(values, &1)))} do
      {[], nil} -> {:ok, values}
      {[], field} -> failure("Flow field is invalid", %{path: [field]})
      {rev_errors, _field} -> {:error, Enum.reverse(rev_errors)}
    end
  end

  defp record(_attrs, _fields, _mode, _extra), do: failure("Flow field must be a map")

  defp unknown_fields(attrs, allowed) do
    attrs
    |> Map.keys()
    |> Enum.reject(&(&1 in allowed))
    |> Enum.sort_by(&:erlang.term_to_binary/1)
    |> Enum.map(fn key ->
      Error.validation_error("unknown Flow field: #{inspect(key)}", %{path: [key], key: key})
    end)
  end

  # Lowered data can omit a defaulted field or set it to nil. Canonical data
  # holds every field.
  defp field_value(attrs, field, :lowered) do
    case Map.fetch(attrs, field) do
      {:ok, nil} -> lowered_default(field, nil)
      {:ok, value} -> value
      :error -> lowered_default(field, {:__missing_flow_field__})
    end
  end

  defp field_value(attrs, field, :canonical), do: Map.get(attrs, field, {:__missing_flow_field__})

  defp lowered_default(field, _unset) when field in [:params, :meta], do: %{}
  defp lowered_default(:needs, _unset), do: []
  defp lowered_default(:schema, _unset), do: Jido.Joi.map()
  defp lowered_default(:on_error, _unset), do: :fail_fast
  defp lowered_default(:on_failure, _unset), do: nil
  defp lowered_default(_field, unset), do: unset

  defp validate(
         _type,
         %ValidationError{details: %{flow_field_errors: errors}},
         _mode
       ),
       do: carried_errors(errors)

  defp validate(_type, {:__missing_flow_field__}, _mode), do: failure("Flow field is required")

  defp validate(:name, value, :lowered) when is_atom(value) and not is_nil(value),
    do: validate(:name, Atom.to_string(value), :canonical)

  defp validate(:name, value, _mode) do
    case Config.validate_name(value) do
      :ok -> {:ok, value}
      {:error, message} -> failure(message)
    end
  end

  defp validate(:needs, values, mode) when is_list(values) do
    if List.improper?(values) do
      failure("component needs must be a proper list")
    else
      with {:ok, names} <- sequence(values, &need_name(&1, mode)) do
        unique(names, names, "component needs contains a duplicate")
      end
    end
  end

  defp validate(:needs, _value, _mode), do: failure("component needs must be a list")
  defp validate(:meta, value, _mode), do: value_result(Value.validate_object(value), value)

  defp validate(:schema, value, mode) do
    case Config.schema(value, "iterate state schema") do
      {:ok, normalized} when mode == :canonical and normalized != value ->
        failure("Flow artifact contains non-canonical data", %{reason: :non_canonical})

      result ->
        result
    end
  end

  defp validate({:value, scope}, value, :lowered), do: Value.prepare(value, scope)

  defp validate({:value, scope}, value, :canonical),
    do: value_result(Value.validate(value, scope), value)

  defp validate({:params, _scope}, nil, :canonical),
    do: failure("Flow artifact contains non-canonical data", %{reason: :non_canonical})

  defp validate({:params, scope}, value, mode), do: validate({:value, scope}, value, mode)

  defp validate({:condition, scope}, value, mode)
       when is_boolean(value) or is_struct(value, Jido.Flow.Ref) or
              is_struct(value, Jido.Expr.Operation),
       do: validate({:value, scope}, value, mode)

  defp validate({:condition, _scope}, _value, _mode),
    do: failure("condition must be a Boolean, Flow reference, or Jido.Expr")

  defp validate({:target, kinds}, value, mode), do: target_record(value, kinds, mode)

  defp validate({:call, kinds, scope}, %{kind: :flow, target: target} = value, mode)
       when scope in [:reduce_params, :iterate_params] and is_struct(target, Jido.Flow) and not is_struct(value),
       do: record(value, [kind: {:kind, kinds}, target: :inline_flow, params: {:params, scope}], mode)

  defp validate({:call, kinds, scope}, %{} = value, mode) when not is_struct(value),
    do: record(value, [kind: {:kind, kinds}, target: :module, params: {:params, scope}], mode)

  defp validate({:call, _, _}, _value, _mode),
    do: failure("Flow call must be a kind, target, and params record")

  defp validate({:kind, kinds}, value, _mode) do
    if value in kinds,
      do: {:ok, value},
      else:
        failure("Flow call has the wrong target kind", %{
          expected: kinds,
          actual: value,
          reason: :invalid_target_kind
        })
  end

  defp validate(:module, value, _mode) when is_atom(value) and value not in [nil, true, false],
    do: {:ok, value}

  defp validate(:module, _value, _mode), do: failure("Flow target must be a module atom")

  defp validate(:on_error, value, _mode) when value in [:fail_fast, :collect_errors],
    do: {:ok, value}

  defp validate(:on_error, value, _mode),
    do: failure("on_error must be :fail_fast or :collect_errors", %{on_error: value})

  defp validate(:parallel_actions, values, mode) when is_list(values) do
    cond do
      values == [] ->
        failure("parallel must contain at least one Action")

      List.improper?(values) ->
        failure("parallel actions must be a proper list")

      true ->
        with {:ok, actions} <- sequence(values, &record(&1, @parallel_action, mode)) do
          unique(actions, Enum.map(actions, & &1.name), "parallel Action names must be unique")
        end
    end
  end

  defp validate(:parallel_actions, _value, _mode),
    do: failure("parallel actions must be a list")

  defp validate(:scope_branches, [_ | _] = branches, mode) do
    if List.improper?(branches),
      do: failure("scope branches must be a proper list"),
      else: sequence(branches, &validate(:inline_flow, &1, mode))
  end

  defp validate(:scope_branches, _value, _mode), do: failure("scope requires at least one branch Flow")
  defp validate(:optional_flow, nil, _mode), do: {:ok, nil}
  defp validate(:optional_flow, flow, mode), do: validate(:inline_flow, flow, mode)

  defp validate(:inline_flow, flow, _mode) when is_struct(flow, Jido.Flow), do: {:ok, flow}
  defp validate(:inline_flow, _value, _mode), do: failure("scope target must be a Jido.Flow value")

  defp validate(:maximum_iterations, value, _mode)
       when is_integer(value) and value in 1..@maximum_iterations,
       do: {:ok, value}

  defp validate(:maximum_iterations, _value, _mode),
    do: failure("iterate max_iterations must be an integer from 1 to #{@maximum_iterations}")

  defp validate(:event, nil, _mode), do: {:ok, nil}

  defp validate(:event, value, _mode) do
    if is_binary(value) and byte_size(value) > 0 and String.valid?(value),
      do: {:ok, value},
      else: failure("wait event must be a non-empty UTF-8 string")
  end

  defp validate(:delay, nil, _mode), do: {:ok, nil}

  defp validate(:delay, value, _mode) when is_integer(value) and value >= 0,
    do: {:ok, value}

  defp validate(:delay, _value, _mode), do: failure("wait delay must be a non-negative integer")

  defp validate(:wait_options, values, mode) when is_list(values) do
    if values != [] and not List.improper?(values) do
      with {:ok, options} <- sequence(values, &record(&1, @wait_option, mode)) do
        validate_wait_options(options)
      end
    else
      failure("wait options must be a non-empty proper list")
    end
  end

  defp validate(:wait_options, _value, _mode), do: failure("wait options must be a list")

  defp validate(:options, values, mode) when is_list(values) do
    cond do
      values == [] ->
        failure("choice must contain at least one option")

      List.improper?(values) ->
        failure("choice options must be a proper list")

      true ->
        with {:ok, options} <- sequence(values, &option(&1, mode)) do
          unique(options, Enum.map(options, & &1.name), "choice option names must be unique")
        end
    end
  end

  defp validate(:options, _value, _mode), do: failure("choice options must be a list")
  defp validate(:state, value, mode), do: state(value, mode)

  defp validate_wait_options(options) do
    if Enum.all?(options, &valid_wait_option?/1) and is_nil(duplicate(Enum.map(options, & &1.name))),
      do: {:ok, options},
      else: failure("wait options need unique names and exactly one timer or event")
  end

  defp valid_wait_option?(o) do
    (is_nil(o.event) and is_integer(o.after_ms) and o.match == %{}) or
      (is_binary(o.event) and is_nil(o.after_ms) and is_map(o.match))
  end

  defp target_record(value, kinds, mode),
    do: record(value, [kind: {:kind, kinds}, target: :module], mode)

  @doc false
  @spec sequence(list(), (term() -> {:ok, term()} | {:error, term()})) ::
          {:ok, list()} | {:error, [Exception.t()]}
  def sequence(values, validator), do: locate(Enum.with_index(values), validator)

  @doc false
  @spec locate([{term(), term()}], (term() -> {:ok, term()} | {:error, term()})) ::
          {:ok, list()} | {:error, [Exception.t()]}
  def locate(located, validator) do
    {values, errors} =
      Enum.reduce(located, {[], []}, fn {value, location}, {values, errors} ->
        case validator.(value) do
          {:ok, value} ->
            {[value | values], errors}

          {:error, nested} ->
            # A failed item always reports an error. It is never dropped.
            nested = field_errors(nested)

            {values, Enum.reduce(nested, errors, &[Error.prefix_path(&1, [location]) | &2])}
        end
      end)

    if errors == [], do: {:ok, Enum.reverse(values)}, else: {:error, Enum.reverse(errors)}
  end

  defp field_errors(nested) do
    case List.wrap(nested) do
      [] -> [Error.validation_error("Flow field is invalid")]
      nested -> nested
    end
  end

  defp unique(values, names, message) do
    case duplicate(names) do
      nil -> {:ok, values}
      name -> failure(message, %{name: name})
    end
  end

  defp duplicate(names), do: List.first(names -- Enum.uniq(names))

  defp value_result(:ok, value), do: {:ok, value}
  defp value_result({:error, error}, _value), do: {:error, error}

  defp need_name(value, mode) do
    case validate(:name, value, mode) do
      {:ok, name} -> {:ok, name}
      {:error, _} -> failure("component needs must contain component names")
    end
  end

  defp failure(message, details \\ %{}), do: {:error, [Error.validation_error(message, details)]}
end
