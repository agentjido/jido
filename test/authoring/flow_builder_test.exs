Code.require_file("support/jido_flow/components.ex", __DIR__)

defmodule Jido.Authoring.FlowBuilderTest do
  use ExUnit.Case, async: false
  @moduletag :authoring

  alias Jido.Flow
  alias Jido.Flow.{Builder, Ref}
  alias Jido.Test.Flow.Authoring.Components.{Child, Decide, Echo, Expand, HandoffFlow}
  alias Jido.Test.Flow.Codec

  defmodule Branch do
    use Jido.Flow, name: "branch"

    flow do
      step "echo", action: Echo, params: input()
      output result("echo")
    end
  end

  # These fixture Actions raise if authoring runs them.
  defmodule Pipeline do
    use Jido.Flow, name: "pipeline"

    flow do
      step "step", action: Echo, params: input()
      step "subflow", action: Child, params: result("step")

      reduce "reduce",
        action: Echo,
        collection: input(:items),
        initial: %{},
        params: %{item: item(), acc: accumulator(), shared: result("subflow")}

      map "map", action: Echo, collection: input(:items), params: %{item: item(), shared: result("reduce")}

      parallel "parallel" do
        action "first", Echo, params: %{map: result("map")}
        action "second", Echo, params: input()
      end

      choice "choice" do
        option "active", condition: input(:active), action: Echo, params: %{parallel: result("parallel")}
        otherwise action: Echo, params: %{parallel: result("parallel")}
      end

      scope "scope", branches: [Branch.flow()], params: result("choice")

      iterate "iterate" do
        state Jido.Joi.map(), initial: result("scope")
        action Echo
        params state()
        repeat 3
      end

      invoke "invoke", decision: Decide, expander: Expand, params: result("iterate")
      timer "timer", after_ms: 50
      await "await", event: "review.done", match: %{id: input(:id)}

      selection "selection" do
        await "approved", event: "review.done"
        timer "expired", after_ms: 50
      end

      output result("selection")
    end
  end

  defp pipeline do
    branch = Builder.new("branch") |> Builder.step(:echo, Echo) |> Builder.build!()

    Builder.new("pipeline")
    |> Builder.step(:step, Echo)
    |> Builder.subflow(:subflow, Child)
    |> Builder.reduce(:reduce, Echo, over: :items)
    |> Builder.map(:map, Echo, over: :items)
    |> Builder.parallel(:parallel,
      actions: [%{name: :first, action: Echo}, %{name: :second, action: Echo, params: Ref.input([])}]
    )
    |> Builder.choice(:choice,
      options: [%{name: :active, condition: Ref.input(:active), action: Echo}],
      fallback: %{action: Echo}
    )
    |> Builder.scope(:scope, branches: [branch])
    |> Builder.iterate(:iterate, action: Echo, repeat: 3)
    |> Builder.invoke(:invoke, decision: Decide, expander: Expand)
    |> Builder.timer(:timer, after_ms: 50, needs: [])
    |> Builder.await(:await, event: "review.done", match: %{id: Ref.input(:id)}, needs: [])
    |> Builder.selection(:selection,
      needs: [],
      options: [%{kind: :await, name: :approved, event: "review.done"}, %{kind: :timer, name: :expired, after_ms: 50}]
    )
    |> Builder.build!()
  end

  test "every declaration matches the DSL and retains its identity through JSON" do
    # Handoff must be the sole terminal of its graph.
    handoff = Builder.new(HandoffFlow.name()) |> Builder.handoff(:route, selector: Expand) |> Builder.build!()
    built = pipeline()

    for {flow, expected} <- [{built, Pipeline.flow()}, {handoff, HandoffFlow.flow()}] do
      assert flow === expected
      assert {:ok, identity} = Flow.semantic_identity(flow)
      assert {:ok, document, catalog} = Codec.encode(flow)
      assert {:ok, decoded} = Codec.decode(document |> JSON.encode!() |> JSON.decode!(), catalog)
      assert decoded === expected
      assert {:ok, ^identity} = Flow.semantic_identity(decoded)
    end

    [section] = Flow.DSL.Schema.sections()

    declarations =
      for entity <- section.entities, entity.name != :__output__, do: String.trim(to_string(entity.name), "_")

    assert Enum.sort(Map.keys(built.components) ++ ["handoff"]) == Enum.sort(["subflow" | declarations])
    nodes = Map.values(built.components) ++ Map.values(handoff.components)
    assert MapSet.new(nodes, & &1.kind) == MapSet.new(Flow.Component.kinds())
  end
end
