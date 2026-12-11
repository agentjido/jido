defmodule Jido.Exec.IdentityLimitTest do
  use ExUnit.Case, async: true

  alias Jido.Exec
  alias Jido.Flow
  alias Jido.Flow.Ref

  defmodule Big do
    use Jido.Action, name: "identity_limit_big"
    @impl true
    def run(%{n: n, label: label}, _context), do: {:ok, %{items: Enum.to_list(1..n)}, [label]}
  end

  defmodule Size do
    use Jido.Action, name: "identity_limit_size"
    @impl true
    def run(%{items: items}, _context), do: {:ok, %{size: length(items)}}
  end

  defp flow!(name, components, output),
    do: Flow.new!(%{name: name, components: components, output: output})

  defp big(name, n), do: %{kind: :step, name: name, action: Big, params: %{n: n, label: name}}

  test "output join hashes only the referenced result" do
    flow = flow!("limit_b", [big("a", 50_100), big("b", 50_100)], %{items: Ref.result("a", :items)})
    assert {:ok, %{items: items}, ["a", "b"]} = Exec.run(flow, %{})
    assert length(items) == 50_100
  end

  test "output join ignores values behind effects-only connections" do
    flow = flow!("limit_c", [big("a", 50_100), big("b", 50_100)], %{done: true})
    assert {:ok, %{done: true}, ["a", "b"]} = Exec.run(flow, %{})
  end

  test "output still reads the Flow input when its expression uses it" do
    flow = flow!("limit_i", [big("a", 10)], %{tag: Ref.input(:tag), items: Ref.result("a", :items)})
    assert {:ok, %{tag: "x", items: items}, ["a"]} = Exec.run(flow, %{tag: "x"})
    assert length(items) == 10
  end

  test "a component join hashes only referenced results, with an ordering-only need" do
    flow =
      flow!(
        "limit_n",
        [
          big("a", 50_100),
          big("b", 50_100),
          %{kind: :step, name: "size", action: Size, params: %{items: Ref.result("a", :items)}, needs: ["b"]}
        ],
        Ref.result("size")
      )

    assert {:ok, %{size: 50_100}, ["a", "b"]} = Exec.run(flow, %{})
  end

  test "a wide join of medium results stays under the item limit" do
    components = for index <- 1..150, do: big("s#{index}", 800)
    output = Map.new(1..150, fn index -> {"s#{index}", Ref.result("s#{index}", :items)} end)

    assert {:ok, results, effects} = Exec.run(flow!("limit_w", components, output), %{})
    assert map_size(results) == 150
    assert length(effects) == 150
    assert Enum.all?(results, fn {_name, items} -> length(items) == 800 end)
  end

  test "one fact above the item limit" do
    flow = flow!("limit_d", [big("a", 100_100)], %{done: true})
    assert {:ok, %{done: true}, ["a"]} = Exec.run(flow, %{})
  end
end
