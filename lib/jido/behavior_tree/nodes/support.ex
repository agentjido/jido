defmodule Jido.BehaviorTree.Nodes.Support do
  @moduledoc false

  alias Jido.BehaviorTree.{Node, Status, Tick}

  @type composite_mode :: :selector | :sequence
  @type decorator_mode :: :failer | :inverter | :succeeder

  defmacro __using__(opts) do
    kind = Keyword.fetch!(opts, :kind)
    mode = Keyword.fetch!(opts, :mode)
    new_doc = Keyword.fetch!(opts, :new_doc)
    spec = kind_spec(kind, opts, new_doc)
    struct_ast = struct_and_tick_ast()

    quote do
      unquote(spec.schema)
      unquote(struct_ast)
      unquote(spec.new)

      @doc unquote(spec.tick_doc)
      @impl true
      @spec tick_with_context(t(), Jido.BehaviorTree.Tick.t()) ::
              {Jido.BehaviorTree.Status.t(), t(), Jido.BehaviorTree.Tick.t()}
      def tick_with_context(%__MODULE__{} = state, tick) do
        Jido.BehaviorTree.Nodes.Support.unquote(spec.tick_fun)(state, tick, unquote(mode))
      end

      @impl true
      @spec halt(t()) :: t()
      def halt(%__MODULE__{} = state) do
        Jido.BehaviorTree.Nodes.Support.unquote(spec.halt_fun)(state)
      end
    end
  end

  @spec tick_composite(state, Tick.t(), composite_mode()) :: {Status.t(), state, Tick.t()} when state: Node.t()
  def tick_composite(%_{children: children, current_index: index} = state, tick, mode) do
    {prefix, remaining} = Enum.split(children, index)
    step_children(state, Enum.reverse(prefix), remaining, index, tick, mode)
  end

  @spec halt_composite(state) :: state when state: Node.t()
  def halt_composite(%_{children: children} = state) do
    halted_children = Enum.map(children, &Node.execute_halt/1)
    %{state | children: halted_children, current_index: 0}
  end

  @spec tick_decorator(state, Tick.t(), decorator_mode()) :: {Status.t(), state, Tick.t()} when state: Node.t()
  def tick_decorator(%_{child: child} = state, tick, mode) do
    {status, updated_child, updated_tick} = Node.execute_tick_with_context(child, tick)
    {transform_status(status, mode), %{state | child: updated_child}, updated_tick}
  end

  @spec halt_decorator(state) :: state when state: Node.t()
  def halt_decorator(%_{child: child} = state) do
    %{state | child: Node.execute_halt(child)}
  end

  defp kind_spec(:composite, opts, new_doc) do
    %{
      schema: composite_schema_ast(Keyword.fetch!(opts, :children_doc)),
      new: composite_new_ast(new_doc),
      tick_doc: """
      Context-aware tick that threads the tick through child nodes.

      Used by `Tree.tick_with_context/2` to ensure agent state and directives
      are properly accumulated as children execute.
      """,
      tick_fun: :tick_composite,
      halt_fun: :halt_composite
    }
  end

  defp kind_spec(:decorator, opts, new_doc) do
    %{
      schema: decorator_schema_ast(Keyword.fetch!(opts, :child_doc)),
      new: decorator_new_ast(new_doc),
      tick_doc: "Context-aware tick that preserves child tick mutations.",
      tick_fun: :tick_decorator,
      halt_fun: :halt_decorator
    }
  end

  defp composite_schema_ast(children_doc) do
    quote do
      @schema Zoi.struct(
                __MODULE__,
                %{
                  children: Zoi.list(Zoi.any(), description: unquote(children_doc)),
                  current_index:
                    Zoi.integer(description: "Index of currently executing child")
                    |> Zoi.min(0)
                    |> Zoi.default(0)
                },
                coerce: true
              )
    end
  end

  defp composite_new_ast(new_doc) do
    quote do
      @doc unquote(new_doc)
      @spec new(list(Jido.BehaviorTree.Node.t())) :: t()
      def new(children) when is_list(children) do
        %__MODULE__{children: children, current_index: 0}
      end
    end
  end

  defp decorator_schema_ast(child_doc) do
    quote do
      @schema Zoi.struct(
                __MODULE__,
                %{
                  child: Zoi.any(description: unquote(child_doc))
                },
                coerce: true
              )
    end
  end

  defp decorator_new_ast(new_doc) do
    quote do
      @doc unquote(new_doc)
      @spec new(Jido.BehaviorTree.Node.t()) :: t()
      def new(child) do
        %__MODULE__{child: child}
      end
    end
  end

  defp struct_and_tick_ast do
    quote unquote: false do
      @type t :: unquote(Zoi.type_spec(@schema))

      @enforce_keys Zoi.Struct.enforce_keys(@schema)
      defstruct Zoi.Struct.struct_fields(@schema)

      @doc "Returns the Zoi schema for this module"
      def schema, do: @schema

      @behaviour Jido.BehaviorTree.Node

      @impl true
      def tick(state, tick) do
        {status, state, _tick} = tick_with_context(state, tick)
        {status, state}
      end
    end
  end

  defp step_children(state, visited_rev, [], _index, tick, mode) do
    {continue_status(mode), %{state | children: Enum.reverse(visited_rev), current_index: 0}, tick}
  end

  defp step_children(state, visited_rev, [child | rest], index, tick, mode) do
    {status, updated_child, updated_tick} = Node.execute_tick_with_context(child, tick)
    continue = continue_status(mode)

    case status do
      ^continue ->
        step_children(state, [updated_child | visited_rev], rest, index + 1, updated_tick, mode)

      :running ->
        children = rebuild_children(visited_rev, updated_child, rest)
        {:running, %{state | children: children, current_index: index}, updated_tick}

      terminal when terminal in [:success, :failure] ->
        children = rebuild_children(visited_rev, updated_child, rest)
        {terminal, %{state | children: children, current_index: 0}, updated_tick}

      {:error, _reason} = error ->
        children = rebuild_children(visited_rev, updated_child, rest)
        {error, %{state | children: children, current_index: 0}, updated_tick}
    end
  end

  defp continue_status(:selector), do: :failure
  defp continue_status(:sequence), do: :success

  defp rebuild_children(visited_rev, updated_child, rest) do
    Enum.reverse(visited_rev, [updated_child | rest])
  end

  defp transform_status(:success, :failer), do: :failure
  defp transform_status(:failure, :failer), do: :failure
  defp transform_status(:success, :succeeder), do: :success
  defp transform_status(:failure, :succeeder), do: :success
  defp transform_status(:success, :inverter), do: :failure
  defp transform_status(:failure, :inverter), do: :success
  defp transform_status(:running, _mode), do: :running
  defp transform_status({:error, _reason} = error, _mode), do: error
end
