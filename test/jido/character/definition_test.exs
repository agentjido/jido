defmodule Jido.Character.DefinitionTest do
  use Covenant.Case, component: "jido.plugin.character", async: true
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character.Definition

  @custom %{
    module: __MODULE__,
    extensions: [:memory, :goals],
    defaults: %{name: "Test"},
    adapter: SomeAdapter,
    adapter_opts: [table: :test]
  }

  @defaults %{extensions: [], defaults: %{}, adapter: Jido.Character.Persistence.Memory, adapter_opts: []}

  test "struct requires module and fills defaults" do
    defn = %Definition{module: __MODULE__}
    assert Map.take(defn, Map.keys(@defaults)) == @defaults
    assert Map.take(struct!(Definition, @custom), Map.keys(@custom)) == @custom

    assert_raise ArgumentError, fn -> struct!(Definition, %{}) end
  end

  test "new/1 fills defaults, keeps custom values and requires module" do
    assert {:ok, defn} = Definition.new(%{module: __MODULE__})
    assert defn.module == __MODULE__
    assert Map.take(defn, Map.keys(@defaults)) == @defaults

    assert {:ok, custom} = Definition.new(@custom)
    assert Map.take(custom, Map.keys(@custom)) == @custom

    assert {:error, _} = Definition.new(%{})
  end

  test "new!/1 returns the struct or raises" do
    assert %Definition{module: __MODULE__} = Definition.new!(%{module: __MODULE__})
    assert_raise ArgumentError, fn -> Definition.new!(%{}) end
  end

  test "schema/0 returns the Zoi schema" do
    assert %Zoi.Types.Struct{} = Definition.schema()
  end
end
