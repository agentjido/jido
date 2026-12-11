defmodule Jido.Exec.Node.Lifecycle do
  @moduledoc false

  alias Jido.Exec.{Fact, Runtime, Validation}
  alias Runic.Workflow
  alias Runic.Workflow.SingleOutput.{Context, Result}

  @type execution_result ::
          {:ok, term(), [term()]}
          | {:ok, term(), [term()], :none | :handoff}
          | {:error, Exception.t()}

  @doc false
  @spec connect(struct(), struct() | [struct()], Workflow.t(), atom()) :: Workflow.t()
  def connect(node, parents, workflow, kind) when is_list(parents) do
    join = parents |> Enum.map(& &1.hash) |> Workflow.Join.new()
    workflow = Enum.reduce(parents, workflow, &Workflow.add_step(&2, &1, join))
    connect(node, join, workflow, kind)
  end

  def connect(node, parent, workflow, kind) do
    workflow
    |> Workflow.add_step(parent, node)
    |> Workflow.draw_connection(node, node, :component_of, properties: %{kind: kind})
    |> Workflow.register_component(node)
  end

  @doc false
  @spec run(struct(), term(), Context.t(), (map() -> execution_result())) :: Result.t()
  def run(node, input, %Context{} = context, work) when is_function(work, 1) do
    result =
      Runtime.with_application_logging(fn ->
        Runtime.with_execution_context(context.runtime, fn ->
          work.(Fact.unwrap(input))
        end)
      end)

    publish(result, node, input, context)
  end

  defp publish({:ok, value, effects}, node, input, context),
    do: publish({:ok, value, effects, :none}, node, input, context)

  defp publish({:ok, value, effects, control}, _node, input, context) do
    output = Fact.localize(%{value: value, effects: effects, control: control})
    Fact.result(input, context, output, metadata(effects, control))
  end

  defp publish({:error, error}, node, _input, _context),
    do: Result.failure(attach_source(error, node))

  # The Output node reads effects from fact metadata. A restored fact reference
  # keeps its metadata when its value is not loaded.
  defp metadata([], :handoff), do: %{jido: %{control: :handoff}}
  defp metadata([], _control), do: %{}
  defp metadata(effects, :handoff), do: %{jido: %{control: :handoff, effects: effects}}
  defp metadata(effects, _control), do: %{jido: %{effects: effects}}

  defp attach_source(error, node) do
    details = Map.get(error, :details, %{})

    path =
      case Map.get(details, :node_path) do
        nil ->
          node.node_path

        path when is_list(path) ->
          if Enum.take(path, length(node.node_path)) == node.node_path,
            do: path,
            else: node.node_path ++ path
      end

    extra =
      %{}
      |> maybe_put(:node, if(Map.has_key?(details, :node), do: nil, else: node.name))
      |> Map.put(:node_path, path)

    location = if Map.has_key?(details, :source), do: nil, else: node.location
    Validation.attach_source(error, location, extra)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
