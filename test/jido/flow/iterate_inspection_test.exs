defmodule Jido.Flow.IterateInspectionTest do
  use ExUnit.Case, async: true

  defmodule Count do
    use Jido.Action,
      name: "iterate_inspection_count",
      schema: Zoi.object(%{n: Zoi.integer()}, unrecognized_keys: :preserve)

    def run(%{n: n}, _context), do: {:ok, %{n: n + 1}}
  end

  @state_schema Zoi.object(%{n: Zoi.integer()}, unrecognized_keys: :preserve)

  defmodule CountFlow do
    use Jido.Flow, name: "iterate_inspection_flow"

    flow do
      iterate "loop" do
        state Zoi.object(%{n: Zoi.integer()}, unrecognized_keys: :preserve), initial: %{n: 0}
        action Count
        params %{n: state(:n)}
        update %{n: body_result(:n)}
        while state(:n) < 2
        max_iterations 5
      end

      output result("loop")
    end
  end

  test "to_map keeps an Iterate state schema as its Zoi value" do
    map = Jido.Flow.to_map(CountFlow.flow())

    assert [%{name: "loop", state: %{schema: @state_schema, initial: %{n: 0}}}] = map.components
  end

  test "explain returns for an Iterate Flow" do
    assert {:ok, %{components: [%{state: %{schema: @state_schema}}]}} =
             Jido.Flow.explain(CountFlow.flow())
  end

  test "to_map and explain return for the ReAct Flow" do
    flow = Jido.AI.Reasoning.ReAct.flow()

    assert %{name: name, components: [_ | _]} = Jido.Flow.to_map(flow)
    assert {:ok, %{name: ^name, components: [_ | _]}} = Jido.Flow.explain(flow)
  end
end
