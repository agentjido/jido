defmodule Jido.Character.EvolveTest do
  use Covenant.Case, component: "jido.plugin.character", async: true
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character
  alias Jido.Character.Test.AgingCharacter

  defp with_memory(entry) do
    {:ok, char} = Character.new(%{name: "Bob"})
    {:ok, char} = Character.add_memory(char, entry.content, Map.to_list(Map.delete(entry, :content)))
    char
  end

  describe "evolve/2 with age" do
    test "ages integer ages by whole years of elapsed time" do
      cases = [
        {30, [years: 1], 31},
        {30, [years: 5], 35},
        {30, [days: 364], 30},
        {30, [days: 730], 32},
        {30, [days: 365, years: 1], 32},
        {30, [years: 1, age?: false], 30},
        {30, [], 30},
        {30, [days: -10], 30},
        {"ancient", [years: 100], "ancient"}
      ]

      for {age, opts, expected} <- cases do
        {:ok, char} = Character.new(%{name: "Bob", identity: %{age: age}})
        {:ok, evolved} = Character.evolve(char, opts)

        assert evolved.identity.age == expected, "age #{inspect(age)} with #{inspect(opts)}"
        expected_version = if expected == age, do: char.version, else: char.version + 1
        assert evolved.version == expected_version, "version with #{inspect(opts)}"
      end
    end

    test "carries partial years only when age_days is set" do
      char = Character.new!(%{name: "Bob", identity: %{age: 30, age_days: 0, role: "Guide"}})
      first = Character.evolve!(char, days: 200)
      assert first.version == char.version + 1
      assert first.identity.age_days == 200

      second = Character.evolve!(first, days: 200)
      assert %{age: 31, age_days: 35, role: "Guide"} = second.identity
      assert second.identity == Character.evolve!(char, days: 400).identity

      legacy = Character.new!(%{name: "Bob", identity: %{age: 30}})
      assert legacy |> Character.evolve!(days: 200) |> Character.evolve!(days: 200) == legacy
    end

    test "accepts an older identity without the age_days key" do
      char = Character.new!(%{name: "Bob", identity: %{age: 30}})
      legacy = %{char | identity: Map.delete(char.identity, :age_days)}
      assert Character.evolve!(legacy, days: 200) == legacy
      assert Character.evolve!(legacy, days: 400).identity.age == 31
    end

    test "keeps the remainder across updates and resets it at a birthday" do
      char = Character.new!(%{name: "Bob", identity: %{age: 30, age_days: 364.5}})
      updated = Character.update!(char, %{identity: %{role: "Guide"}})
      evolved = Character.evolve!(updated, days: 365.5, years: 1)
      assert evolved.identity.age == 33
      assert evolved.identity.age_days == 0
    end

    test "does not count paused days or advance descriptive ages" do
      char = Character.new!(%{name: "Bob", identity: %{age: 30, age_days: 364}})
      assert Character.evolve!(char, days: 1, age?: false) == char
      descriptive = Character.update!(char, %{identity: %{age: "ancient"}})
      assert Character.evolve!(descriptive, days: 1) == descriptive
    end

    test "rejects remainders outside a year" do
      for days <- [-1, 365] do
        assert {:error, _} = Character.new(%{name: "Bob", identity: %{age: 30, age_days: days}})
      end
    end

    test "leaves a character without identity or memories unchanged" do
      {:ok, char} = Character.new(%{name: "Bob"})

      assert {:ok, ^char} = Character.evolve(char, years: 1, days: 30)
    end
  end

  describe "evolve/2 with memory decay" do
    test "compounds decay per day and keeps the entry's other fields" do
      char = with_memory(%{content: "Event", importance: 1.0, decay_rate: 0.1, category: "test"})

      for days <- [1, 7] do
        {:ok, evolved} = Character.evolve(char, days: days)

        assert [entry] = evolved.memory.entries
        assert_in_delta entry.importance, :math.pow(0.9, days), 0.001
        assert %{content: "Event", category: "test", decay_rate: 0.1, timestamp: %DateTime{}} = entry
      end
    end

    test "prunes entries below memory_prune_below, which nil disables" do
      {:ok, char} = Character.new(%{name: "Bob"})
      {:ok, char} = Character.add_memory(char, "Fading", importance: 0.1, decay_rate: 0.5)
      {:ok, char} = Character.add_memory(char, "Strong", importance: 0.9, decay_rate: 0.01)

      {:ok, pruned} = Character.evolve(char, days: 7)
      assert [%{content: "Strong"}] = pruned.memory.entries

      {:ok, kept} = Character.evolve(char, days: 30, memory_prune_below: nil)
      assert length(kept.memory.entries) == 2

      {:ok, strict} = Character.evolve(char, days: 1, memory_prune_below: 0.9)
      assert strict.memory.entries == []
    end

    test "skips memory when memory? is false or nothing decays" do
      char = with_memory(%{content: "Event", importance: 1.0, decay_rate: 0.5})
      assert {:ok, ^char} = Character.evolve(char, days: 30, memory?: false)

      fixed = with_memory(%{content: "Fixed", importance: 0.5, decay_rate: 0.0})
      assert {:ok, ^fixed} = Character.evolve(fixed, days: 3, age?: false)
    end

    test "multiple smaller evolutions equal one big evolution" do
      char = with_memory(%{content: "Event", importance: 1.0, decay_rate: 0.1})

      [once] = Character.evolve!(char, days: 10).memory.entries

      [twice] =
        char |> Character.evolve!(days: 5) |> Character.evolve!(days: 5) |> Map.fetch!(:memory) |> Map.fetch!(:entries)

      assert_in_delta once.importance, twice.importance, 0.0001
    end

    test "an entry without importance or decay uses the schema defaults (#60)" do
      entry = %{content: "Bare", timestamp: DateTime.utc_now()}
      {:ok, char} = Character.new(%{name: "Bob"})
      char = put_in(char, [Access.key(:memory)], %{entries: [entry]})

      {:ok, evolved} = Character.evolve(char, days: 1, memory_prune_below: nil)

      defaults = struct(Jido.Character.Schema.MemoryEntry)
      [decayed] = evolved.memory.entries
      assert_in_delta decayed.importance, defaults.importance * (1 - defaults.decay_rate), 1.0e-9
      assert evolved.memory.capacity == struct(Jido.Character.Schema.Memory).capacity
    end
  end

  describe "evolve!/2" do
    test "module-based evolve/2 and evolve!/2 delegate to Character" do
      {:ok, char} = AgingCharacter.new()

      assert {:ok, %{identity: %{age: 26}}} = AgingCharacter.evolve(char, years: 1)
      assert %{identity: %{age: 27}} = AgingCharacter.evolve!(char, years: 2)
      assert AgingCharacter.evolve!(char) == char
    end

    test "raises when the evolved character is invalid" do
      {:ok, char} = Character.new(%{name: "Bob", identity: %{age: 30}})
      broken = Map.put(char, :name, String.duplicate("x", 101))

      assert_raise ArgumentError, ~r/^Evolution failed: name:/, fn ->
        Character.evolve!(broken, years: 1)
      end
    end
  end
end
