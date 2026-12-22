defmodule Jido.Flow.Builder do
  @moduledoc """
  Builds a `Jido.Flow` with the pipe operator and ordinary functions.

      alias Jido.Flow.Builder, as: Flow

      Flow.new("deliberation")
      |> Flow.reduce(:discussion, Converse, over: :jurors)
      |> Flow.map(:beliefs, UpdateBeliefs, over: :jurors)
      |> Flow.map(:votes, CastVerdict, over: :jurors)
      |> Flow.step(:consensus, EvaluateConsensus)
      |> Flow.build()

  Each declaration returns a new builder. Reuse a prefix to make several definitions.
  `build/2` passes a data definition to `Jido.Flow.new/1`. It checks the graph
  without running Actions. Pass the resulting Flow to `Jido.Exec`, or use
  `Jido.Durable` for a Flow with waits. Use the module DSL for inline code
  and compile-time extensions.

  ## Data and order

  * The first call receives the Flow input. Later calls receive the previous
    result. A Map or Parallel produces a list, so a following Step receives
    a map keyed by the component name, such as `%{votes: votes}`. The same
    rule selects the default output.
  * Map and Reduce pass `:item` to the Action. Reduce also passes `:acc`.
    After a single result they include it as `:shared`. In the example,
    each juror receives the discussion before voting.
  * `over: :jurors` reads the input field. Immediately after a Map over that
    key it reads the updated items instead. Omit `:over` after Map or Parallel
    to use the list directly. Use `over: Jido.Flow.Ref.input(:jurors)` to
    read the original list at any point.
  * Explicit `:params` replace the defaults. Use `Jido.Flow.Ref` and `Jido.Expr`
    to select inputs and results. Only references and `:needs` create edges.
    Each component accepts `:needs` and `:meta`. Waits default to needing the
    preceding component. Use `needs: []` to remove that default.

  Invalid builder options raise `ArgumentError`. Graph errors are returned by
  `build/2` or raised by `build!/2`.
  """

  alias Jido.Flow.Ref

  @opaque t :: %__MODULE__{attrs: map(), nodes: [map()], last_over: atom() | nil}
  @type name :: atom() | String.t()
  @enforce_keys [:attrs]
  defstruct [:attrs, :last_over, nodes: []]

  @doc "Start a definition with optional `:description`, `:schema` and `:output_schema`."
  @spec new(String.t(), keyword()) :: t()
  def new(name, opts \\ []) do
    opts = Keyword.validate!(opts, [:description, :schema, :output_schema])
    %__MODULE__{attrs: Map.put(Map.new(opts), :name, name)}
  end

  @doc "Pass the preceding output to an Action. The first step gets the entire input."
  @spec step(t(), name(), module(), keyword()) :: t()
  def step(builder, name, action, opts \\ []) do
    add(builder, name, :step, opts, [params: previous(builder)], %{action: action})
  end

  @doc "Call a child Flow module. Use `scope/3` for nested Flow values."
  @spec subflow(t(), name(), module(), keyword()) :: t()
  def subflow(builder, name, flow, opts \\ []) do
    add(builder, name, :subflow, opts, [params: previous(builder)], %{flow: flow})
  end

  @doc """
  Map an Action over a collection. Set `:over` to an input key, a list, a
  reference or an expression. After Map, omit `:over` or repeat the same
  input key to use the last result. Use `on_error: :collect_errors` to
  keep the result of each attempt.

  Set `:shared` to pass a value alongside the default `:item`, for example
  `shared: Ref.result(:discussion)` after another Map. This replaces any
  implicit shared value. Use `:params` alone to replace all bindings.
  """
  @spec map(t(), name(), module(), keyword()) :: t()
  def map(builder, name, action, opts \\ []) do
    collection(builder, :map, name, action, opts, [:on_error, :shared])
  end

  @doc "Fold items with an Action or a built Flow from `:over` in order. The accumulator starts at `:initial`, which defaults to `%{}`."
  @spec reduce(t(), name(), module() | Jido.Flow.t(), keyword()) :: t()
  def reduce(builder, name, action, opts \\ []) do
    collection(builder, :reduce, name, action, opts, initial: %{})
  end

  @doc """
  Run the first match in `:options` or the required `:fallback` Action.

      Builder.choice(builder, :route,
        options: [%{name: :priority, condition: Ref.input(:urgent), action: Expedite}],
        fallback: %{action: QueueOrder}
      )

  Each entry can supply its own `:params`.
  """
  @spec choice(t(), name(), keyword()) :: t()
  def choice(builder, name, opts) do
    fields =
      opts
      |> options([:options, :fallback])
      |> calls(:options, builder)
      |> Map.update(:fallback, nil, &default_params(&1, builder))

    append(builder, name, :choice, fields)
  end

  @doc """
  Run named `:actions` in parallel. Each entry supplies `:name`, `:action`
  and optional `:params`. Pass `on_error: :collect_errors` to keep failures.
  """
  @spec parallel(t(), name(), keyword()) :: t()
  def parallel(builder, name, opts) do
    fields = opts |> options([:actions, :on_error]) |> calls(:actions, builder)
    append(builder, name, :parallel, fields)
  end

  @doc "Race nested Flow values. Accepts :branches, :condition, :on_failure and :params."
  @spec scope(t(), name(), keyword()) :: t()
  def scope(builder, name, opts) do
    add(builder, name, :scope, opts, [
      :branches,
      :on_failure,
      :condition,
      params: previous(builder)
    ])
  end

  @doc """
  Loop with :action or :flow. A Flow can be a module or a built value.
  The initial state defaults to the previous output,
  the body receives that state and its result replaces it. Override using
  :state (a map with :initial, :schema and :update) and :params.

  Use :repeat alone, or :while or :completion with :max_iterations.
  """
  @spec iterate(t(), name(), keyword()) :: t()
  def iterate(builder, name, opts) do
    fields =
      opts
      |> options([:action, :flow, :repeat, :while, :completion, :max_iterations, state: %{}, params: Ref.state()])
      |> termination()

    state = fields.state

    if not is_map(state) or is_struct(state) do
      raise ArgumentError, "expected :state to be a map with :initial, :schema or :update"
    end

    state = Map.merge(%{initial: previous(builder), update: Ref.body_result()}, state)
    append(builder, name, :iterate, %{fields | state: state})
  end

  @doc "Run a :decision Action and an :expander Action within the current execution."
  @spec invoke(t(), name(), keyword()) :: t()
  def invoke(builder, name, opts) do
    add(builder, name, :invoke, opts, [:decision, :expander, params: previous(builder)])
  end

  @doc "End a root Flow with a :selector that returns a successor instruction."
  @spec handoff(t(), name(), keyword()) :: t()
  def handoff(builder, name, opts) do
    add(builder, name, :handoff, opts, [:selector, params: previous(builder)])
  end

  @doc "Wait :after_ms milliseconds. Like other waits, follows the last node unless :needs is set."
  @spec timer(t(), name(), keyword()) :: t()
  def timer(builder, name, opts), do: wait(builder, name, :timer, opts, [:after_ms])

  @doc "Wait for an :event with an optional payload :match."
  @spec await(t(), name(), keyword()) :: t()
  def await(builder, name, opts), do: wait(builder, name, :await, opts, [:event, :match])

  @doc """
  Wait for the first of the named `:await` and `:timer` entries in `:options`.

      Builder.selection(builder, :approval,
        options: [
          %{kind: :await, name: :approved, event: "review.done"},
          %{kind: :timer, name: :expired, after_ms: 60_000}
        ]
      )
  """
  @spec selection(t(), name(), keyword()) :: t()
  def selection(builder, name, opts), do: wait(builder, name, :selection, opts, [:options])

  @doc "Select the final Flow output. No components can follow this declaration."
  @spec output(t(), term()) :: t()
  def output(%{attrs: %{output: _}}, _), do: raise(ArgumentError, "output already declared")
  def output(builder, value), do: %{builder | attrs: Map.put(builder.attrs, :output, value)}

  @doc "Validate the graph with Jido. Optionally select a custom `:output`."
  @spec build(t(), keyword()) :: {:ok, Jido.Flow.t()} | {:error, Exception.t()}
  def build(builder, opts \\ []), do: Jido.Flow.new(definition(builder, opts))

  @doc "Like `build/2`, but raise on an invalid Flow."
  @spec build!(t(), keyword()) :: Jido.Flow.t()
  def build!(builder, opts \\ []), do: Jido.Flow.new!(definition(builder, opts))

  defp definition(builder, opts) do
    builder =
      case Keyword.validate!(opts, [:output]) do
        [] -> builder
        [output: value] -> output(builder, value)
      end

    builder.attrs
    |> Map.put(:components, Enum.reverse(builder.nodes))
    |> Map.put_new(:output, previous(builder))
  end

  defp add(builder, name, kind, opts, fields, fixed \\ %{}) do
    append(builder, name, kind, Map.merge(fixed, options(opts, fields)))
  end

  defp options(opts, fields), do: opts |> Keyword.validate!([:needs, :meta] ++ fields) |> Map.new()

  defp append(builder, name, kind, fields, key \\ nil)

  defp append(%{attrs: %{output: _}}, _, _, _, _),
    do: raise(ArgumentError, "output must be the final declaration")

  defp append(builder, name, kind, fields, key) do
    node = Map.merge(fields, %{kind: kind, name: name})
    %{builder | nodes: [node | builder.nodes], last_over: key}
  end

  defp calls(opts, key, builder) do
    Map.update(opts, key, [], fn
      entries when is_list(entries) ->
        if List.improper?(entries), do: entries, else: Enum.map(entries, &default_params(&1, builder))

      invalid ->
        invalid
    end)
  end

  defp default_params(%{} = call, builder) when not is_struct(call), do: Map.put_new(call, :params, previous(builder))
  defp default_params(invalid, _), do: invalid

  defp wait(builder, name, kind, opts, fields) do
    needs =
      case builder.nodes do
        [] -> []
        [prev | _] -> [prev.name]
      end

    add(builder, name, kind, Keyword.put_new(opts, :needs, needs), fields)
  end

  defp termination(fields) do
    {rule, rest} = Map.split(fields, [:repeat, :while, :completion, :max_iterations])

    case rule do
      %{repeat: n} when map_size(rule) == 1 and is_integer(n) ->
        Map.merge(rest, %{max_iterations: n, completion: Jido.Expr.new!(:>=, [Ref.iteration_index(), n])})

      %{max_iterations: limit, while: condition} when map_size(rule) == 2 ->
        Map.merge(rest, %{max_iterations: limit, completion: Jido.Expr.new!(:not, [condition])})

      %{completion: _, max_iterations: _} when map_size(rule) == 2 ->
        fields

      _ ->
        raise ArgumentError, "use :repeat alone or one of :while and :completion with :max_iterations"
    end
  end

  defp collection(builder, kind, name, action, opts, fields) do
    {over, opts} = opts |> options([:over, :params] ++ fields) |> Map.pop(:over)
    {source, key} = source(builder, over)

    params =
      case builder.nodes do
        [] -> %{item: Ref.item()}
        [%{kind: prev} | _] when prev in [:map, :parallel] -> %{item: Ref.item()}
        _ -> %{item: Ref.item(), shared: previous(builder)}
      end

    params = if kind == :reduce, do: Map.put(params, :acc, Ref.accumulator()), else: params
    target = if kind == :reduce and is_struct(action, Jido.Flow), do: :flow, else: :action
    fields = Map.merge(%{target => action, collection: source, params: params}, bind_shared(opts))
    append(builder, name, kind, fields, key)
  end

  defp bind_shared(%{shared: _, params: _}),
    do: raise(ArgumentError, "use :shared with the default item binding or :params to replace all bindings")

  defp bind_shared(%{shared: shared} = opts),
    do: opts |> Map.delete(:shared) |> Map.put(:params, %{item: Ref.item(), shared: shared})

  defp bind_shared(opts), do: opts

  defp source(_, %Ref{} = ref), do: {ref, nil}
  defp source(_, %Jido.Expr.Operation{} = expr), do: {expr, nil}
  defp source(_, items) when is_list(items), do: {items, nil}

  defp source(%{nodes: [%{kind: kind, name: name} | _], last_over: key}, over)
       when kind in [:map, :parallel] and (is_nil(over) or over == key),
       do: {Ref.result(name), key}

  defp source(_, key) when is_atom(key) and key not in [nil, true, false],
    do: {Ref.input(key), key}

  defp source(_, value) do
    raise ArgumentError,
          "expected :over to be an input key, reference, expression or list, got #{inspect(value)}. " <>
            "Only a preceding map or parallel supplies a default collection."
  end

  defp previous(%{nodes: []}), do: Ref.input([])

  defp previous(%{nodes: [%{kind: kind, name: name} | _]}) when kind in [:map, :parallel],
    do: %{name => Ref.result(name)}

  defp previous(%{nodes: [%{name: name} | _]}), do: Ref.result(name)
end
