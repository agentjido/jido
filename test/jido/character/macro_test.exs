defmodule Jido.Character.MacroTest do
  use Covenant.Case, component: "jido.plugin.character", async: true
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character.Definition
  alias Jido.Character.Test.ConfiguredCharacter
  alias Jido.Character.Test.CustomRendererCharacter
  alias Jido.Character.Test.DeepDefaultsCharacter, as: DeepDefaults
  alias Jido.Character.Test.OverridingCharacter, as: Overriding
  alias Jido.Character.Test.SimpleCharacter

  test "accessors report the module's configuration and the defaults" do
    assert %Definition{module: SimpleCharacter} = SimpleCharacter.definition()
    assert SimpleCharacter.defaults() == %{name: "Simple", personality: %{values: ["helpfulness"]}}

    assert SimpleCharacter.extensions() == []
    assert ConfiguredCharacter.extensions() == [:memory, :goals]

    assert SimpleCharacter.adapter() == Jido.Character.Persistence.Memory
    assert ConfiguredCharacter.adapter() == Jido.Character.Test.Adapter
    assert ConfiguredCharacter.adapter_opts() == [table: :test_chars]

    assert SimpleCharacter.renderer() == Jido.Character.Context.Renderer
    assert CustomRendererCharacter.renderer() == Jido.Character.Test.Renderer
    assert CustomRendererCharacter.renderer_opts() == [prefix: "Module"]
  end

  test "new/0,1 merges overrides over the defaults and generates an id" do
    {:ok, char} = SimpleCharacter.new()
    assert char.name == "Simple"
    assert char.personality.values == ["helpfulness"]
    assert is_binary(char.id)

    assert {:ok, %{name: "Custom"}} = SimpleCharacter.new(%{name: "Custom"})
  end

  test "update/2 and the add_* helpers delegate to Jido.Character" do
    {:ok, char} = SimpleCharacter.new()

    assert {:ok, %{name: "Updated", version: 2}} = SimpleCharacter.update(char, %{name: "Updated"})
    assert {:ok, %{knowledge: [%{content: "K"}]}} = SimpleCharacter.add_knowledge(char, "K")
    assert {:ok, %{memory: %{entries: [%{content: "M"}]}}} = SimpleCharacter.add_memory(char, "M")
    assert {:ok, %{instructions: ["I"]}} = SimpleCharacter.add_instruction(char, "I")
    assert {:ok, %{personality: %{traits: ["T"]}}} = SimpleCharacter.add_trait(char, "T")
    assert {:ok, %{personality: %{values: ["helpfulness", "V"]}}} = SimpleCharacter.add_value(char, "V")
    assert {:ok, %{personality: %{quirks: ["Q"]}}} = SimpleCharacter.add_quirk(char, "Q")
    assert {:ok, %{voice: %{expressions: ["E"]}}} = SimpleCharacter.add_expression(char, "E")
    assert {:ok, %{identity: %{facts: ["F"]}}} = SimpleCharacter.add_fact(char, "F")
  end

  test "rendering uses the module's renderer unless the call overrides it" do
    {:ok, char} = CustomRendererCharacter.new()

    assert CustomRendererCharacter.to_system_prompt(char) == "Module: CustomRendered"

    assert CustomRendererCharacter.to_system_prompt(char, renderer_opts: [prefix: "Override"]) ==
             "Override: CustomRendered"

    assert message_text(CustomRendererCharacter.to_context(char)) == "Module: CustomRendered"

    assert message_text(CustomRendererCharacter.to_context(char, renderer: Jido.Character.Context.Renderer)) =~
             "# Character: CustomRendered"
  end

  defp message_text(%{messages: [%{content: parts}]}), do: Enum.map_join(parts, "", & &1.text)

  describe "defaults and overrides (#55, #57, #58)" do
    test "new/1 deep merges nested overrides, replaces lists and accepts string keys" do
      {:ok, char} = DeepDefaults.new(%{identity: %{role: "Editor"}})
      assert %{role: "Editor", background: "Academic", facts: ["Has PhD"]} = char.identity

      {:ok, char} = DeepDefaults.new(%{"identity" => %{"facts" => ["New fact"]}})
      assert %{role: "Researcher", background: "Academic", facts: ["New fact"]} = char.identity
    end

    test "raising variants and accessors go through the module's overridable functions" do
      char = Overriding.new!(%{})
      assert char.description == "from new/1"
      assert char.name == "Overridden"

      assert Overriding.update!(char, %{}).description == "from update/2"
      assert Overriding.evolve!(char, days: 3).description == "from evolve/2 3"
      assert Overriding.adapter() == Jido.Character.Persistence.Memory
      assert Overriding.defaults() == %{name: "Overridden"}
    end

    test "new!/1 still raises ArgumentError on invalid data" do
      assert_raise ArgumentError, ~r/^Invalid character: name:/, fn -> DeepDefaults.new!(%{name: 123}) end
    end
  end
end
