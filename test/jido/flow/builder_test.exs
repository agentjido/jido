defmodule Jido.Flow.BuilderTest do
  use Covenant.Case, component: "jido.flow.builder", async: true
  @moduletag obligation: "jido.flow.builder.I1"

  alias Jido.Flow.Builder, as: Flow
  alias Jido.Flow.Ref
  alias Jido.Test.Action.Fixtures.Actions.EchoParamsAction, as: Echo

  defmodule Double do
    use Jido.Action, name: "double"

    @impl true
    def run(%{value: n}, _), do: {:ok, %{value: 2 * n}}
  end

  defmodule Increment do
    use Jido.Action, name: "increment"

    @impl true
    def run(%{item: n}, _) when is_integer(n), do: {:ok, %{value: n + 1}}
    def run(_, _), do: {:error, Jido.Error.validation_error("expected integer")}
  end

  defmodule Add do
    use Jido.Action, name: "add"

    @impl true
    def run(%{item: %{value: n}, acc: %{value: sum}}, _), do: {:ok, %{value: sum + n}}
  end

  test "steps accept the whole input and forward the previous result" do
    flow =
      Flow.new("twice", schema: Jido.Joi.object(%{value: Jido.Joi.integer()}))
      |> Flow.step(:first, Double)
      |> Flow.step(:second, Double)
      |> Flow.build!()

    assert {:ok, %{value: 12}} = Jido.Exec.run(flow, %{value: 3})
    assert {:error, _} = Jido.Exec.run(flow, %{value: "no"})
  end

  test "one definition can branch at authoring time and end in either a list or a fold" do
    base = Flow.new("add") |> Flow.map(:raised, Increment, over: :numbers)
    list = Flow.build!(base)
    sum = base |> Flow.reduce(:sum, Add, initial: %{value: 10}) |> Flow.build!()
    assert {:ok, %{raised: [%{value: 3}, %{value: 5}]}} = Jido.Exec.run(list, %{numbers: [2, 4]})
    assert {:ok, %{value: 18}} = Jido.Exec.run(sum, %{numbers: [2, 4]})
    assert {:ok, %{value: 10}} = Jido.Exec.run(sum, %{numbers: []})
  end

  test "a repeated key, an omitted source and a result reference all use the updated items" do
    base = Flow.new("updates") |> Flow.map(:first, Increment, over: :numbers)
    flow = base |> Flow.map(:next, Echo) |> Flow.build!()

    for source <- [:numbers, Ref.result(:first)] do
      assert flow === base |> Flow.map(:next, Echo, over: source) |> Flow.build!()
    end

    assert {:ok, %{next: [%{item: %{value: 3}}]}} = Jido.Exec.run(flow, %{numbers: [2]})
  end

  test "a Map after Parallel uses its results unless an input key selects a different list" do
    base =
      Flow.new("pair") |> Flow.parallel(:pair, actions: [%{name: :one, action: Double}, %{name: :two, action: Echo}])

    input = %{value: 2, pair: [7]}
    flow = base |> Flow.map(:rows, Echo) |> Flow.build!()
    assert flow === base |> Flow.map(:rows, Echo, over: Ref.result(:pair)) |> Flow.build!()

    assert {:ok, %{rows: [%{item: %{name: "one", value: %{value: 4}}}, %{item: %{name: "two", value: ^input}}]}} =
             Jido.Exec.run(flow, input)

    from_key =
      base
      |> Flow.map(:rows, Echo, over: :pair)
      |> Flow.map(:again, Echo)
      |> Flow.map(:last, Echo, over: :pair)
      |> Flow.build!()

    assert {:ok, %{last: [%{item: %{item: %{item: 7}}}]}} = Jido.Exec.run(from_key, input)
  end

  test "shared keeps the latest item binding and creates a dependency on its source" do
    base =
      Flow.new("review")
      |> Flow.step(:discussion, Double, params: %{value: Ref.input(:seed)})
      |> Flow.map(:beliefs, Increment, over: :jurors)

    flow = base |> Flow.map(:votes, Echo, shared: Ref.result(:discussion)) |> Flow.build!()

    assert {:ok, %{"votes" => %{effective: ["beliefs", "discussion"]}}} = Jido.Flow.dependencies(flow)
    input = %{seed: 4, jurors: [1, 3]}

    assert {:ok, %{votes: [%{item: %{value: 2}, shared: %{value: 8}}, %{item: %{value: 4}, shared: %{value: 8}}]}} =
             Jido.Exec.run(flow, input)

    original =
      base
      |> Flow.map(:votes, Echo, over: Ref.input(:jurors), shared: Ref.result(:discussion))
      |> Flow.build!()

    assert {:ok, %{votes: [%{item: 1, shared: %{value: 8}}, %{item: 3, shared: %{value: 8}}]}} =
             Jido.Exec.run(original, input)

    explicit =
      base
      |> Flow.map(:votes, Echo, params: %{item: Ref.item(), shared: Ref.result(:discussion)})
      |> Flow.build!()

    assert flow === explicit
  end

  test "a shared binding and replacement parameters are mutually exclusive" do
    assert_raise ArgumentError, ~r/use :shared .*:params/, fn ->
      Flow.map(Flow.new("ambiguous"), :row, Echo, over: :values, params: %{}, shared: false)
    end
  end

  test "explicit shared data replaces the preceding result even when false or nil" do
    base = Flow.new("review") |> Flow.step(:discussion, Double)

    for shared <- [false, nil] do
      flow = base |> Flow.map(:votes, Echo, over: :jurors, shared: shared) |> Flow.build!()
      assert {:ok, %{votes: [%{item: 1, shared: ^shared}]}} = Jido.Exec.run(flow, %{value: 2, jurors: [1]})
    end
  end

  test "explicit inputs bypass the previous map and different keys stay independent" do
    flow =
      Flow.new("independent")
      |> Flow.map(:first, Increment, over: :nums)
      |> Flow.map(:original, Increment, over: Ref.input(:nums))
      |> Flow.map(:other, Increment, over: :other)
      |> Flow.build!(output: %{a: Ref.result(:first), b: Ref.result(:original), c: Ref.result(:other)})

    {:ok, graph} = Jido.Flow.dependencies(flow)
    assert Enum.all?(graph, fn {_, deps} -> deps.effective == [] end)

    assert {:ok, %{a: [%{value: 3}], b: [%{value: 3}], c: [%{value: 8}]}} =
             Jido.Exec.run(flow, %{nums: [2], other: [7]})
  end

  test "explicit parameters replace defaults and preserve control edges" do
    flow =
      Flow.new("explicit")
      |> Flow.step(:seed, Double, params: %{value: Ref.input(:n)})
      |> Flow.map(:scaled, Double,
        over: Ref.input(:nums),
        params: %{value: Ref.item()},
        needs: [:seed]
      )
      |> Flow.build!()

    assert {:ok, %{"scaled" => %{references: [], needs: ["seed"]}}} = Jido.Flow.dependencies(flow)
    assert {:ok, %{scaled: [%{value: 8}]}} = Jido.Exec.run(flow, %{n: 1, nums: [4]})
  end

  test "Jido can stop on an item failure or return individual errors" do
    input = %{nums: [1, "bad", 2]}
    base = Flow.new("errors")
    fail = base |> Flow.map(:items, Increment, over: :nums) |> Flow.build!()

    collect =
      base |> Flow.map(:items, Increment, over: :nums, on_error: :collect_errors) |> Flow.build!()

    assert {:error, %{message: "expected integer"}} = Jido.Exec.run(fail, input)

    assert {:ok, %{items: [%{status: :ok}, %{status: :error}, %{status: :ok}]}} =
             Jido.Exec.run(collect, input)
  end

  test "native validation handles empty graphs, duplicate names and unknown references" do
    assert {:error, %Jido.Error.ValidationError{}} = Flow.new("empty") |> Flow.build()

    assert {:error, %Jido.Error.ValidationError{}} =
             Flow.new("duplicate")
             |> Flow.step(:a, Double)
             |> Flow.step("a", Double)
             |> Flow.build()

    assert_raise Jido.Error.ValidationError, fn ->
      Flow.new("missing") |> Flow.step(:a, Double, params: Ref.result(:unknown)) |> Flow.build!()
    end
  end

  test "builder option errors point to the offending operation" do
    assert_raise ArgumentError, ~r/:over/, fn -> Flow.map(Flow.new("bad"), :a, Increment) end

    assert_raise ArgumentError, ~r/ovel/, fn ->
      Flow.map(Flow.new("bad"), :a, Increment, ovel: :nums)
    end
  end

  test "a bounded loop can stop early or fail at its limit" do
    flow =
      Flow.new("bounded")
      |> Flow.iterate(:loop, action: Double, while: Jido.Expr.new!(:<, [Ref.state(:value), 4]), max_iterations: 2)
      |> Flow.build!()

    assert {:ok, %{iterations: 0, output: nil}} = Jido.Exec.run(flow, %{value: 4})
    assert {:ok, %{iterations: 1, state: %{value: 4}}} = Jido.Exec.run(flow, %{value: 2})
    assert {:ok, %{iterations: 2, state: %{value: 4}}} = Jido.Exec.run(flow, %{value: 1})
    assert {:error, %{phase: :iterate_exhaustion}} = Jido.Exec.run(flow, %{value: 0})
  end

  test "option validation happens before defaults can hide duplicate keys" do
    base = Flow.new("bad")
    assert_raise ArgumentError, ~r/actions/, fn -> Flow.parallel(base, :pair, actions: [], actions: []) end
    assert_raise ArgumentError, ~r/state/, fn -> Flow.iterate(base, :counter, repeat: 1, state: %{}, state: %{}) end
    assert_raise ArgumentError, ~r/:state/, fn -> Flow.iterate(base, :counter, repeat: 1, state: :invalid) end
    assert_raise ArgumentError, ~r/:repeat/, fn -> Flow.iterate(base, :counter, while: true) end
    assert_raise ArgumentError, ~r/:repeat/, fn -> Flow.iterate(base, :counter, repeat: 2, while: true) end
  end

  test "output, metadata, item references and a literal list" do
    base =
      Flow.new("indexed",
        description: "index a list",
        output_schema: Jido.Joi.object(%{first: Jido.Joi.integer()})
      )
      |> Flow.map(:rows, Echo,
        over: [7, 8],
        meta: %{label: "index"},
        params: %{index: Ref.item_index(), id: Ref.item_id(), value: Ref.item()}
      )

    selection = %{first: Ref.result(:rows, [0, :value])}
    closed = Flow.output(base, selection)
    built = Flow.build!(closed)
    assert built == Flow.build!(base, output: selection)
    assert built.components["rows"].meta == %{label: "index"}
    assert {:ok, %{first: 7}} = Jido.Exec.run(built, %{})
    assert_raise ArgumentError, ~r/final declaration/, fn -> Flow.step(closed, :extra, Echo) end
    assert_raise ArgumentError, ~r/already declared/, fn -> Flow.build(closed, output: %{}) end
  end

  test "invalid conditions, waits, cycles, targets and terminal edges stay visible" do
    base = Flow.new("bad")

    for invalid <- [
          Flow.choice(base, :bad, options: [], fallback: %{action: Echo}),
          Flow.parallel(base, :bad, actions: [%{name: :dup, action: Echo}, %{name: :dup, action: Echo}]),
          Flow.parallel(base, :bad, actions: [%{name: :ok, action: Echo} | :bad]),
          Flow.scope(base, :bad, branches: [UnknownChild]),
          Flow.scope(base, :bad, branches: []),
          Flow.timer(base, :bad, after_ms: -1),
          Flow.await(base, :bad, event: ""),
          Flow.selection(base, :bad, options: [%{kind: :timer, name: :late, event: "unexpected"}]),
          Flow.iterate(base, :bad, repeat: 0, action: Echo),
          Flow.iterate(base, :bad, repeat: 1, action: Echo, flow: UnknownChild),
          Flow.invoke(base, :bad, decision: Echo),
          Flow.step(base, :bad, Echo, params: Ref.item()),
          base |> Flow.step(:first, Echo, needs: [:second]) |> Flow.step(:second, Echo),
          base |> Flow.handoff(:next, selector: Echo) |> Flow.step(:after, Echo)
        ] do
      assert {:error, %Jido.Error.ValidationError{}} = Flow.build(invalid)
    end
  end
end
