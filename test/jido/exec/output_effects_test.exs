defmodule Jido.Exec.OutputEffectsTest do
  use ExUnit.Case, async: true

  alias Jido.Exec
  alias Jido.Exec.Node.Output
  alias Jido.Flow
  alias Jido.Flow.Ref
  alias Runic.Workflow
  alias Runic.Workflow.{FactRef, Join}
  alias Runic.Workflow.SingleOutput.{Context, Result}

  defmodule Note do
    use Jido.Action, name: "output_effects_note"
    @impl true
    def run(%{label: label}, _context), do: {:ok, %{label: label}, [label]}
  end

  defmodule Quiet do
    use Jido.Action, name: "output_effects_quiet"
    @impl true
    def run(%{label: label}, _context), do: {:ok, %{label: label}}
  end

  defp step(name, action, needs \\ []),
    do: %{kind: :step, name: name, action: action, params: %{label: Ref.input(:prefix)}, needs: needs}

  # "a" and "b" run first, "c" needs both, and only "c" reaches the output.
  defp flow do
    Flow.new!(%{
      name: "output_effects",
      components: [step("b", Note), step("a", Note), step("c", Note, ["a", "b"]), step("q", Quiet, ["c"])],
      output: Ref.result("q")
    })
  end

  # The Output node reads one binding, which a join of its sources feeds.
  defp output_join(workflow) do
    output = Enum.find(Multigraph.vertices(workflow.graph), &is_struct(&1, Output))
    [%{v1: binding}] = Multigraph.in_edges(workflow.graph, output, by: :flow)
    [%{v1: %Join{} = join}] = Multigraph.in_edges(workflow.graph, binding, by: :flow)
    {output, join}
  end

  defp run(workflow, prefix) do
    Workflow.execute(workflow, Jido.Exec.Fact.local_value(%{prefix: prefix}))
  end

  test "effects of components outside the output expression keep Flow order" do
    assert {:ok, %{label: "x"}, ["x", "x", "x"]} = Exec.run(flow(), %{prefix: "x"})
  end

  test "the Output node joins the input and the Flow's end, not every component" do
    chain =
      Flow.new!(%{
        name: "output_effects_chain",
        components:
          for index <- 1..20 do
            step("s#{index}", Note, if(index == 1, do: [], else: ["s#{index - 1}"]))
          end,
        output: Ref.result("s20")
      })

    {_output, join} = chain |> Exec.Compiler.compile!() |> output_join()

    assert length(join.joins) == 2
    assert {:ok, %{label: "x"}, effects} = Exec.run(chain, %{prefix: "x"})
    assert effects == List.duplicate("x", 20)
  end

  test "a fact reference without its value still gives its effects" do
    {workflow, _execution} = flow() |> Exec.Compiler.compile!() |> run("x")
    {output, _join} = output_join(workflow)

    [result] = Workflow.productions(workflow, output.name)
    input = Map.fetch!(workflow.graph.vertices, elem(result.ancestry, 1))

    references =
      for name <- ["a", "b", "c"], fact <- Workflow.productions(workflow, name), reduce: workflow do
        current ->
          reference = struct!(FactRef, Map.drop(Map.from_struct(fact), [:value]))
          %{current | graph: Multigraph.replace_vertex(current.graph, fact, reference)}
      end

    assert Output.effects(output, references, input) == ["x", "x", "x"]
  end

  test "each run of one compiled workflow returns its own effects" do
    {workflow, first} = flow() |> Exec.Compiler.compile!() |> run("one")
    {workflow, second} = run(workflow, "two")

    assert {:ok, %{label: "one"}, ["one", "one", "one"]} = Exec.Result.project(workflow, first)
    assert {:ok, %{label: "two"}, ["two", "two", "two"]} = Exec.Result.project(workflow, second)
  end

  test "a workflow saved with effects as join bindings keeps them" do
    {output, _join} = flow() |> Exec.Compiler.compile!() |> output_join()

    bindings = %{
      input: %{prefix: "x"},
      results: %{"q" => %{label: "x"}},
      controls: %{"q" => :none},
      effects: %{"a" => [:first], "b" => [:second], "c" => [:third]}
    }

    assert %Result{metadata: %{jido: %{effects: [:first, :second, :third]}}} =
             Output.run(output, bindings, %Context{})
  end
end
