defmodule Jido.Exec.FactTest do
  use ExUnit.Case, async: true

  alias Jido.Exec.Fact, as: JidoFact
  alias Jido.Session
  alias Runic.Identity.Canonical
  alias Runic.Identity.CanonicalError
  alias Runic.Workflow.Fact, as: RunicFact

  defmodule Echo do
    use Jido.Action, name: "fact_echo"

    @impl true
    def run(params, _context), do: {:ok, params}
  end

  test "the innermost large container below the fact root is stored once by digest" do
    items = Enum.to_list(1..2_000)
    ports = %{value: %{items: items}, effects: [], control: :none}

    localized = JidoFact.localize(ports)

    assert %{value: %{items: %JidoFact.LocalValue{}}, effects: [], control: :none} = localized
    assert JidoFact.unwrap(localized) === ports
    assert %RunicFact{} = RunicFact.new(value: List.duplicate(localized, 100), ancestry: {:join, :root})
  end

  test "a large binary below the fact root is stored once by digest" do
    blob = :binary.copy(<<7>>, 70_000)
    ports = %{value: %{blob: blob, name: "small"}, effects: [], control: :none}

    localized = JidoFact.localize(ports)

    assert %{value: %{blob: %JidoFact.LocalValue{digest: digest}, name: "small"}} = localized
    assert digest == :crypto.hash(:sha256, :erlang.term_to_binary(blob, [:deterministic]))
    assert JidoFact.unwrap(localized) === ports
    assert JidoFact.localize(%{value: blob}) == %{value: JidoFact.local_value(blob)}
  end

  test "a container whose binaries exceed the byte limit is stored once by digest" do
    chunks = List.duplicate(:binary.copy(<<7>>, 30_000), 3)
    ports = %{value: %{chunks: chunks, tag: :binary.copy(<<1>>, 30_000)}, effects: [], control: :none}

    localized = JidoFact.localize(ports)

    assert %{value: %{chunks: %JidoFact.LocalValue{value: ^chunks}, tag: tag}} = localized
    assert is_binary(tag)
    assert JidoFact.unwrap(localized) === ports
  end

  test "a compacted parent hashes its compacted children once" do
    blobs = List.duplicate(:binary.copy(<<7>>, 70_000), 300)
    ports = %{value: %{messages: Enum.map(blobs, &%{content: &1})}, effects: [], control: :none}

    localized = JidoFact.localize(ports)

    # The list is compacted as a whole, so no binary gets its own local value.
    assert %{value: %{messages: %JidoFact.LocalValue{value: messages}}} = localized
    assert messages === ports.value.messages
    assert JidoFact.unwrap(localized) === ports
  end

  test "a large fact root stays a plain container and keeps nested local values" do
    reference = make_ref()
    root = Map.new(1..2_000, &{&1, &1}) |> Map.put(:reference, reference)

    localized = JidoFact.localize(%{outer: root})

    assert is_map(localized) and not is_struct(localized)
    assert JidoFact.unwrap(localized) === %{outer: root}
    assert JidoFact.unwrap(JidoFact.localize(%{again: localized})) === %{again: %{outer: root}}
  end

  test "localized turns bound Session document identity whatever its size" do
    small_document =
      Session.new(id: "session:small", now: 1)
      |> Session.append(%{kind: "turn.note", payload: %{"text" => "hi"}})
      |> Session.encode()

    large_document =
      Session.new(id: "session:large", now: 1)
      |> Session.append(
        Enum.map(1..1_000, fn index ->
          fields = Map.new(1..48, fn field -> {"field_#{field}", index + field} end)
          %{kind: "turn.note", payload: Map.put(fields, "index", index)}
        end)
      )
      |> Session.encode()

    for document <- [small_document, large_document] do
      localized = JidoFact.localize(%{turn: %{session: document}})

      # The identity budget stays fixed; only the digest depends on the document.
      assert JidoFact.unwrap(localized) === %{turn: %{session: document}}
      assert is_binary(Canonical.encode!(localized, max_items: 100, max_bytes: 4_096))
    end

    assert_raise CanonicalError, fn -> Canonical.encode!(%{turn: %{session: large_document}}) end
  end

  test "local facts preserve improper lists at the root and in nested values" do
    reference = make_ref()

    for value <- [[1 | :tail], [reference | :tail], %{nested: {[1 | :tail], [[2 | :tail]]}}] do
      assert value === value |> local_root() |> JidoFact.value()
    end
  end

  test "native facts propagate local identity from wrapped improper lists" do
    root = local_root([1 | :tail])
    native_fact = RunicFact.new(value: [root.value], ancestry: {:native_join, root.hash})

    child =
      JidoFact.child(native_fact,
        value: %{payload: [2 | :tail]},
        ancestry: {:jido_node, native_fact.hash}
      )

    assert JidoFact.value(child) === %{payload: [2 | :tail]}
  end

  test "unwrap handles improper native lists containing wrapped values" do
    reference = make_ref()
    value = [JidoFact.local_value(reference) | :tail]

    assert JidoFact.unwrap(value) === [reference | :tail]

    for input <- [value, [1 | :tail]] do
      parent = local_root(input)
      child = JidoFact.child(parent, value: [1 | :tail], ancestry: {:jido_node, parent.hash})

      assert child.meta == %{jido: %{identity_mode: :local}}
      assert JidoFact.value(child) === [1 | :tail]
    end
  end

  test "run/4 preserves improper lists in Action input and output" do
    params = %{payload: [1 | :tail], nested: %{values: [[2 | :tail]]}}

    assert {:ok, ^params} = Jido.Exec.run(Echo, params)
  end

  test "local facts preserve process-local values across native Runic facts" do
    reference = make_ref()
    root = local_root(%{reference: reference})

    native_fact =
      RunicFact.new(
        value: [root.value],
        ancestry: {:native_join, root.hash}
      )

    child =
      JidoFact.child(native_fact,
        value: %{reference: reference, uri: URI.parse("/home")},
        ancestry: {:jido_node, native_fact.hash}
      )

    assert JidoFact.value(child) == %{reference: reference, uri: URI.parse("/home")}
  end

  test "local facts bound deeply nested identity documents" do
    value = Enum.reduce(1..100, :leaf, fn _index, nested -> [nested] end)

    assert value == value |> local_root() |> JidoFact.value()
  end

  test "canonical facts still reject process-local child values" do
    parent = RunicFact.new(value: %{})

    assert_raise CanonicalError, fn ->
      JidoFact.child(parent, value: make_ref(), ancestry: {:jido_node, parent.hash})
    end
  end

  test "Projectable structs containing non-canonical values round-trip cleanly in local facts and run/4" do
    non_canonical_instruction =
      Jido.Instruction.new!(target: Echo, params: %{pid: self(), list: [1 | :tail]})

    root = local_root(%{instruction: non_canonical_instruction})
    assert JidoFact.value(root) === %{instruction: non_canonical_instruction}

    assert {:ok, %{instruction: ^non_canonical_instruction}} =
             Jido.Exec.run(Echo, %{instruction: non_canonical_instruction})
  end

  defp local_root(value) do
    RunicFact.new(
      value: JidoFact.localize(value),
      meta: %{jido: %{identity_mode: :local}}
    )
  end
end
