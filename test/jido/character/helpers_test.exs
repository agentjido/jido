defmodule Jido.Character.HelpersTest do
  use Covenant.Case, component: "jido.plugin.character", async: true
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character
  alias Jido.Character.Schema.Trait

  setup do
    {:ok, char} = Character.new(%{name: "Test"})
    {:ok, char: char}
  end

  test "string list helpers append one or many items and bump the version", %{char: char} do
    helpers = [
      {&Character.add_instruction/2, [:instructions]},
      {&Character.add_value/2, [:personality, :values]},
      {&Character.add_quirk/2, [:personality, :quirks]},
      {&Character.add_expression/2, [:voice, :expressions]},
      {&Character.add_fact/2, [:identity, :facts]},
      {&Character.add_trait/2, [:personality, :traits]}
    ]

    for {add, path} <- helpers do
      path = Enum.map(path, &Access.key/1)
      {:ok, one} = add.(char, "First")
      {:ok, many} = add.(one, ["Second", "Third"])

      assert get_in(many, path) == ["First", "Second", "Third"], inspect(path)
      assert many.version == char.version + 2
    end
  end

  describe "add_knowledge/2,3" do
    test "accepts a string, a map or a mixed list, with options for strings", %{char: char} do
      {:ok, char} = Character.add_knowledge(char, "Expert in Elixir", category: "skills", importance: 0.9)
      {:ok, char} = Character.add_knowledge(char, %{content: "Knows Rust", importance: 0.8})

      {:ok, char} =
        Character.add_knowledge(char, ["Knows Python", %{content: "Knows OTP", importance: 0.7}], category: "lang")

      {:ok, char} = Character.add_knowledge(char, "Plain")

      assert [
               %{content: "Expert in Elixir", category: "skills", importance: 0.9},
               %{content: "Knows Rust", category: nil, importance: 0.8},
               %{content: "Knows Python", category: "lang", importance: 0.5},
               %{content: "Knows OTP", category: nil, importance: 0.7},
               %{content: "Plain", category: nil, importance: 0.5}
             ] = char.knowledge
    end
  end

  describe "add_memory/2,3" do
    test "accepts a string, a map or a mixed list, with options for strings", %{char: char} do
      {:ok, updated} = Character.add_memory(char, "Important event", importance: 0.9, category: "events")
      {:ok, updated} = Character.add_memory(updated, %{content: "User said hello", importance: 0.4})

      {:ok, updated} =
        Character.add_memory(updated, ["Listed", %{content: "Mapped", importance: 0.6}], category: "list")

      assert [
               %{content: "Important event", importance: 0.9, category: "events"},
               %{content: "User said hello", importance: 0.4, category: nil},
               %{content: "Listed", importance: 0.5, category: "list"},
               %{content: "Mapped", importance: 0.6, category: nil}
             ] = updated.memory.entries

      assert [%DateTime{}, _, %DateTime{}, _] = Enum.map(updated.memory.entries, & &1.timestamp)
      assert updated.memory.capacity == 100
      assert updated.version == char.version + 3
    end

    test "keeps only the newest entries within capacity" do
      {:ok, char} = Character.new(%{name: "Test", memory: %{capacity: 2}})

      {:ok, one_by_one} =
        Enum.reduce(~w(A B C D E), {:ok, char}, fn content, {:ok, c} -> Character.add_memory(c, content) end)

      assert Enum.map(one_by_one.memory.entries, & &1.content) == ["D", "E"]

      {:ok, listed} = Character.add_memory(char, ["A", "B", "C"])
      assert Enum.map(listed.memory.entries, & &1.content) == ["B", "C"]
    end
  end

  describe "add_trait/2,3" do
    test "applies intensity to strings but keeps maps as given", %{char: char} do
      {:ok, updated} = Character.add_trait(char, "analytical", intensity: 0.9)
      {:ok, updated} = Character.add_trait(updated, %{name: "patient", intensity: 0.7})
      {:ok, updated} = Character.add_trait(updated, ["curious", %{name: "calm", intensity: 0.2}], intensity: 0.6)

      assert updated.personality.traits == [
               %Trait{name: "analytical", intensity: 0.9},
               %Trait{name: "patient", intensity: 0.7},
               %Trait{name: "curious", intensity: 0.6},
               %Trait{name: "calm", intensity: 0.2}
             ]
    end
  end

  test "helpers treat a nil section as empty", %{char: char} do
    nil_section = &Map.put(char, &1, nil)

    assert {:ok, %{identity: %{facts: ["Fact"]}}} = Character.add_fact(nil_section.(:identity), "Fact")
    assert {:ok, %{personality: %{traits: ["calm"]}}} = Character.add_trait(nil_section.(:personality), "calm")
    assert {:ok, %{voice: %{expressions: ["Hm"]}}} = Character.add_expression(nil_section.(:voice), "Hm")

    assert {:ok, %{memory: %{entries: [%{content: "Saw"}], capacity: 100}}} =
             Character.add_memory(nil_section.(:memory), "Saw")

    no_identity = nil_section.(:identity)
    assert {:ok, ^no_identity} = Character.evolve(no_identity, years: 1)
  end
end
