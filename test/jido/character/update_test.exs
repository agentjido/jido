defmodule Jido.Character.UpdateTest do
  use Covenant.Case, component: "jido.plugin.character", async: true
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character

  setup do
    {:ok, char} =
      Character.new(%{
        name: "Bob",
        personality: %{values: ["efficiency"]}
      })

    {:ok, char: char}
  end

  describe "update/2" do
    test "preserves opaque extension keys while updating schema fields" do
      extensions = %{"name" => "old", "nested" => %{"role" => "old", "keep" => true}}
      char = Character.new!(%{name: "Bob", identity: %{role: "old"}, extensions: extensions})

      updated =
        Character.update!(char, %{
          "identity" => %{"role" => "new"},
          "extensions" => %{"name" => "new", "nested" => %{"role" => "new"}}
        })

      assert updated.id == char.id
      assert updated.version == char.version + 1
      assert updated.identity.role == "new"
      assert updated.extensions == %{"name" => "new", "nested" => %{"role" => "new", "keep" => true}}
      assert Jason.decode!(Jason.encode!(updated.extensions, maps: :strict)) == updated.extensions
    end

    test "applies fields, keeps identity and bumps version and updated_at", %{char: char} do
      char = %{char | updated_at: ~U[2000-01-01 00:00:00Z]}

      {:ok, updated} = Character.update(char, %{name: "Robert"})

      assert updated.name == "Robert"
      assert updated.id == char.id
      assert updated.created_at == char.created_at
      assert updated.version == char.version + 1
      assert DateTime.compare(updated.updated_at, char.updated_at) == :gt
    end

    test "ignores id, created_at and version in the attributes", %{char: char} do
      {:ok, updated} =
        Character.update(char, %{id: "other", created_at: ~U[2000-01-01 00:00:00Z], version: -5, name: "Robert"})

      assert updated.id == char.id
      assert updated.created_at == char.created_at
      assert updated.version == char.version + 1
      assert updated.name == "Robert"
    end

    test "deep merges nested maps and replaces lists", %{char: char} do
      {:ok, updated} = Character.update(char, %{identity: %{role: "Assistant"}, personality: %{traits: ["helpful"]}})

      assert updated.identity.role == "Assistant"
      assert updated.personality.traits == ["helpful"]
      assert updated.personality.values == ["efficiency"]

      {:ok, replaced} = Character.update(updated, %{personality: %{values: ["clarity"]}})
      assert replaced.personality.values == ["clarity"]
      assert replaced.personality.traits == ["helpful"]

      {:ok, char} = Character.new(%{name: "E", extensions: %{app: %{x: 1, y: 2}, other: true}})
      {:ok, updated} = Character.update(char, %{extensions: %{app: %{y: 3}}})
      assert updated.extensions == %{app: %{x: 1, y: 3}, other: true}
    end

    test "applies nested string keys to struct sections", %{char: char} do
      {:ok, char} = Character.update(char, %{identity: %{role: "Guide", background: "Teacher"}})

      {:ok, updated} = Character.update(char, %{"identity" => %{"role" => "Mentor"}})

      assert updated.identity.role == "Mentor"
      assert updated.identity.background == "Teacher"
    end

    test "starts version at 1 when the character has none", %{char: char} do
      assert {:ok, %{version: 1}} = Character.update(Map.delete(char, :version), %{name: "Robert"})
    end
  end

  describe "update!/2" do
    test "returns the updated character", %{char: char} do
      updated = Character.update!(char, %{description: "Updated"})
      assert updated.description == "Updated"
      assert updated.id == char.id
      assert updated.version == char.version + 1
    end

    test "raises ArgumentError on invalid data", %{char: char} do
      assert_raise ArgumentError, ~r/Invalid update/, fn ->
        Character.update!(char, %{name: String.duplicate("x", 200)})
      end
    end
  end
end
