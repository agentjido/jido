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

  defmodule Blob do
    use Jido.Action, name: "identity_limit_blob"
    @impl true
    def run(%{bytes: bytes, count: count}, _context),
      do: {:ok, %{blobs: List.duplicate(:binary.copy(<<7>>, bytes), count)}}
  end

  defmodule Pass do
    use Jido.Action, name: "identity_limit_pass"
    @impl true
    def run(%{blobs: blobs}, _context), do: {:ok, %{blobs: blobs}}
  end

  defp flow!(name, components, output),
    do: Flow.new!(%{name: name, components: components, output: output})

  defp big(name, n), do: %{kind: :step, name: name, action: Big, params: %{n: n, label: name}}

  test "output join hashes only the referenced result" do
    flow = flow!("limit_b", [big("a", 50_100), big("b", 50_100)], %{items: Ref.result("a", :items)})
    assert {:ok, %{items: items}, ["a", "b"]} = Exec.run(flow, %{})
    assert Enum.count(items) == 50_100
  end

  test "output join ignores values behind effects-only connections" do
    flow = flow!("limit_c", [big("a", 50_100), big("b", 50_100)], %{done: true})
    assert {:ok, %{done: true}, ["a", "b"]} = Exec.run(flow, %{})
  end

  test "output still reads the Flow input when its expression uses it" do
    flow = flow!("limit_i", [big("a", 10)], %{tag: Ref.input(:tag), items: Ref.result("a", :items)})
    assert {:ok, %{tag: "x", items: items}, ["a"]} = Exec.run(flow, %{tag: "x"})
    assert Enum.count(items) == 10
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
    assert Enum.count(effects) == 150
    assert Enum.all?(results, fn {_name, items} -> Enum.count(items) == 800 end)
  end

  defp blob_flow(name) do
    flow!(
      name,
      [
        %{kind: :step, name: "make", action: Blob, params: %{bytes: Ref.input(:bytes), count: Ref.input(:count)}},
        %{kind: :step, name: "pass", action: Pass, params: %{blobs: Ref.result("make", :blobs)}}
      ],
      %{blobs: Ref.result("pass", :blobs)}
    )
  end

  test "one binary result above the byte limit" do
    assert {:ok, %{blobs: [blob]}} = Exec.run(blob_flow("limit_y"), %{bytes: 17_000_000, count: 1})
    assert byte_size(blob) == 17_000_000
  end

  test "medium binaries that together exceed the byte limit" do
    assert {:ok, %{blobs: blobs}} = Exec.run(blob_flow("limit_z"), %{bytes: 60_000, count: 200})
    assert Enum.count(blobs) == 200
    assert Enum.all?(blobs, &(byte_size(&1) == 60_000))
  end

  test "one fact above the item limit" do
    flow = flow!("limit_d", [big("a", 100_100)], %{done: true})
    assert {:ok, %{done: true}, ["a"]} = Exec.run(flow, %{})
  end
end
