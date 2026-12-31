defmodule Jido.Character.SchemaTest do
  use Covenant.Case, component: "jido.plugin.character", async: true
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character.Schema

  defp parse(attrs), do: Zoi.parse(Schema.character(), Map.put_new(attrs, :id, "test"))

  describe "character/0" do
    test "parses minimal character with only id and fills defaults" do
      assert {:ok, result} = parse(%{id: "test-123"})
      assert result.id == "test-123"
      assert result.knowledge == []
      assert result.instructions == []
      assert result.extensions == %{}
      assert result.version == 1
    end

    test "parses complete character with all fields" do
      now = DateTime.utc_now()

      input = %{
        id: "alex-researcher",
        name: "  Alex  ",
        description: "  A curious research assistant  ",
        identity: %{
          age: 30,
          role: "Researcher",
          background: "Former academic",
          facts: ["Has PhD", "Worked at startups"]
        },
        personality: %{
          traits: ["curious", %{name: "patient", intensity: 0.8}],
          values: ["accuracy", "clarity"],
          quirks: ["Uses analogies"]
        },
        voice: %{
          tone: :warm,
          style: "Conversational but precise",
          vocabulary: :conversational,
          expressions: ["Great question!", "Let me explain..."]
        },
        memory: %{
          capacity: 50,
          entries: [%{content: "User likes Elixir", importance: 0.8, decay_rate: 0.05, category: "chat"}]
        },
        knowledge: [%{content: "Expert in Elixir", category: "skills", importance: 0.9}],
        instructions: ["Be helpful", "Ask clarifying questions"],
        extensions: %{custom: %{data: "value"}},
        created_at: now,
        updated_at: now,
        version: 2
      }

      assert {:ok, result} = parse(input)
      assert result.id == "alex-researcher"
      assert result.name == "Alex", "name is trimmed"
      assert result.description == "A curious research assistant", "description is trimmed"
      assert result.identity.age == 30
      assert result.identity.role == "Researcher"

      assert result.personality.traits == [
               "curious",
               %Schema.Trait{name: "patient", intensity: 0.8}
             ]

      assert result.voice.tone == :warm
      assert result.memory.capacity == 50

      assert [%{content: "User likes Elixir", importance: 0.8, decay_rate: 0.05, category: "chat"}] =
               result.memory.entries

      assert [%{content: "Expert in Elixir", category: "skills", importance: 0.9}] = result.knowledge
      assert result.instructions == ["Be helpful", "Ask clarifying questions"]
      assert result.extensions == %{custom: %{data: "value"}}
      assert result.version == 2
    end

    test "fills section defaults" do
      assert {:ok, result} =
               parse(%{
                 identity: %{role: "Helper"},
                 personality: %{traits: [%{name: "curious"}]},
                 voice: %{},
                 memory: %{entries: [%{content: "Something happened"}]},
                 knowledge: [%{content: "Knows things"}]
               })

      assert result.identity.facts == []
      assert result.personality.traits == [%Schema.Trait{name: "curious", intensity: 0.5}]
      assert result.personality.values == []
      assert result.personality.quirks == []
      assert result.voice.tone == :casual
      assert result.voice.expressions == []
      assert result.memory.capacity == 100
      assert [%{importance: 0.5, decay_rate: 0.1, category: nil}] = result.memory.entries
      assert [%{importance: 0.5, category: nil}] = result.knowledge

      assert {:ok, %{memory: %{entries: []}}} = parse(%{memory: %{}})
    end

    test "accepts integer and descriptive ages" do
      for age <- [30, "30s"] do
        assert {:ok, %{identity: %{age: ^age}}} = parse(%{identity: %{age: age}})
      end
    end

    test "accepts every tone and vocabulary" do
      for tone <- [:formal, :casual, :playful, :serious, :warm, :cold, :professional, :friendly] do
        assert {:ok, %{voice: %{tone: ^tone}}} = parse(%{voice: %{tone: tone}})
      end

      for vocab <- [:simple, :technical, :academic, :conversational, :poetic] do
        assert {:ok, %{voice: %{vocabulary: ^vocab}}} = parse(%{voice: %{vocabulary: vocab}})
      end
    end

    test "rejects invalid input" do
      assert {:error, _} = Zoi.parse(Schema.character(), %{name: "Alex"})

      cases = [
        {"empty id", %{id: ""}},
        {"negative version", %{version: -1}},
        {"negative age", %{identity: %{age: -5}}},
        {"intensity > 1", %{personality: %{traits: [%{name: "curious", intensity: 1.5}]}}},
        {"intensity < 0", %{personality: %{traits: [%{name: "curious", intensity: -0.1}]}}},
        {"unknown tone", %{voice: %{tone: :invalid}}},
        {"zero capacity", %{memory: %{capacity: 0}}},
        {"negative capacity", %{memory: %{capacity: -10}}},
        {"memory importance > 1", %{memory: %{entries: [%{content: "E", importance: 1.5}]}}},
        {"memory importance < 0", %{memory: %{entries: [%{content: "E", importance: -0.1}]}}},
        {"decay_rate > 1", %{memory: %{entries: [%{content: "E", decay_rate: 1.5}]}}},
        {"decay_rate < 0", %{memory: %{entries: [%{content: "E", decay_rate: -0.1}]}}},
        {"empty memory content", %{memory: %{entries: [%{content: ""}]}}},
        {"empty knowledge content", %{knowledge: [%{content: ""}]}}
      ]

      for {label, attrs} <- cases do
        assert match?({:error, _}, parse(attrs)), "expected #{label} to be rejected"
      end
    end
  end

  describe "component modules" do
    test "new/1 and new!/1 build each component and new!/1 raises on invalid data" do
      cases = [
        {Schema.Trait, %{name: "curious"}, %{intensity: 0.5}, %{}, ~r/Invalid trait/},
        {Schema.KnowledgeItem, %{content: "Knows Elixir"}, %{importance: 0.5}, %{}, ~r/Invalid knowledge item/},
        {Schema.MemoryEntry, %{content: "Event"}, %{decay_rate: 0.1}, %{}, ~r/Invalid memory entry/},
        {Schema.Memory, %{capacity: 50}, %{entries: []}, %{capacity: -1}, ~r/Invalid memory/},
        {Schema.Identity, %{role: "Assistant"}, %{facts: []}, %{age: -5}, ~r/Invalid identity/},
        {Schema.Personality, %{values: ["honesty"]}, %{traits: []}, %{traits: "not_a_list"}, ~r/Invalid personality/},
        {Schema.Voice, %{tone: :formal}, %{expressions: []}, %{tone: :invalid_tone}, ~r/Invalid voice/}
      ]

      for {module, valid, defaults, invalid, message} <- cases do
        assert {:ok, %^module{} = built} = module.new(valid)
        expected = Map.merge(valid, defaults)
        assert Map.take(built, Map.keys(expected)) == expected, inspect(module)
        assert module.new!(valid) == built
        assert is_map(module.schema())
        assert_raise ArgumentError, message, fn -> module.new!(invalid) end
      end

      assert is_map(Schema.Personality.trait_schema())
    end

    test "new!/0 builds the defaults" do
      assert %Schema.Identity{age: nil, facts: []} = Schema.Identity.new!()
      assert %Schema.Memory{entries: [], capacity: 100} = Schema.Memory.new!()
      assert %Schema.Personality{traits: [], values: [], quirks: []} = Schema.Personality.new!()
      assert %Schema.Voice{tone: :casual, expressions: []} = Schema.Voice.new!()
    end

    test "each schema accessor validates its own component" do
      assert {:ok, %Schema.Identity{role: "Guide"}} = Zoi.parse(Schema.identity(), %{role: "Guide"})
      assert {:ok, %Schema.Personality{values: ["care"]}} = Zoi.parse(Schema.personality(), %{values: ["care"]})
      assert {:ok, %Schema.Voice{tone: :warm}} = Zoi.parse(Schema.voice(), %{tone: :warm})
      assert {:ok, %Schema.Memory{capacity: 3}} = Zoi.parse(Schema.memory(), %{capacity: 3})
      assert {:ok, %Schema.MemoryEntry{content: "m"}} = Zoi.parse(Schema.memory_entry(), %{content: "m"})
      assert {:ok, %Schema.KnowledgeItem{content: "k"}} = Zoi.parse(Schema.knowledge_item(), %{content: "k"})
      assert {:ok, %Schema.Trait{name: "bold"}} = Zoi.parse(Schema.trait_struct(), %{name: "bold"})
    end

    test "trait/0 accepts a plain string or a trait map" do
      assert {:ok, "bold"} = Zoi.parse(Schema.trait(), "bold")
      assert {:ok, %Schema.Trait{name: "bold", intensity: 0.5}} = Zoi.parse(Schema.trait(), %{name: "bold"})
      assert {:error, _} = Zoi.parse(Schema.trait_struct(), "bold")
    end
  end
end
