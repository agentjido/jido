defmodule Jido.Character.NewValidateTest do
  use Covenant.Case, component: "jido.plugin.character", async: true
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character

  describe "validate/1" do
    test "passes attrs with an id and applies defaults" do
      assert {:ok, parsed} = Character.validate(%{id: "test-char"})
      assert parsed.id == "test-char"
      assert parsed.knowledge == []
      assert parsed.instructions == []
      assert parsed.extensions == %{}
      assert parsed.version == 1
    end

    test "missing id fails" do
      assert {:error, errors} = Character.validate(%{name: "Bob"})
      assert is_list(errors)
    end
  end

  describe "new/0,1" do
    test "creates character with generated id, timestamps and version 1" do
      assert {:ok, char} = Character.new()
      assert is_binary(char.id)
      assert String.length(char.id) > 0
      assert %DateTime{} = char.created_at
      assert %DateTime{} = char.updated_at
      assert char.version == 1
    end

    test "accepts custom attrs, explicit ids, string keys and nested sections" do
      {:ok, char} =
        Character.new(%{
          id: "custom-id",
          name: "Bob",
          description: "A test character",
          personality: %{traits: ["curious", %{name: "helpful", intensity: 0.8}], values: ["honesty"]}
        })

      assert char.id == "custom-id"
      assert char.name == "Bob"
      assert char.description == "A test character"
      assert length(char.personality.traits) == 2

      assert {:ok, %{id: "string-key-id"}} = Character.new(%{"id" => "string-key-id"})
    end
  end

  describe "new!/0,1" do
    test "returns the character on success" do
      assert %{name: "Bob", id: id} = Character.new!(%{name: "Bob"})
      assert is_binary(id)
      assert %{version: 1} = Character.new!()
    end

    test "raises ArgumentError on invalid data" do
      assert_raise ArgumentError, ~r/Invalid character/, fn ->
        Character.new!(%{id: ""})
      end
    end
  end
end
