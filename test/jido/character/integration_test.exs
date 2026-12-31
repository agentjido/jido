defmodule Jido.Character.IntegrationTest do
  use Covenant.Case, component: "jido.plugin.character", async: true
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character
  alias Jido.Character.Persistence.Memory
  alias Jido.Character.Test.AliceAssistant

  test "direct API: create, update and render a character" do
    {:ok, char} =
      Character.new(%{
        name: "Bob",
        description: "A helpful assistant",
        personality: %{traits: ["helpful"], values: ["accuracy"]}
      })

    assert char.version == 1

    {:ok, updated} = Character.update(char, %{identity: %{role: "Assistant"}, instructions: ["Be concise"]})

    assert updated.version == 2
    assert updated.identity.role == "Assistant"

    prompt = Character.to_system_prompt(updated)
    assert prompt =~ "Character: Bob"
    assert prompt =~ "helpful assistant"
    assert prompt =~ "Be concise"

    assert %ReqLLM.Context{messages: [%{role: :system}]} = Character.to_context(updated)
  end

  test "module API: defaults apply and creation overrides them" do
    {:ok, alice} = AliceAssistant.new()

    assert alice.name == "Alice"
    assert alice.description =~ "curious AI assistant"
    assert alice.identity.role == "Research Assistant"
    assert length(alice.personality.traits) == 3

    {:ok, alicia} = AliceAssistant.new(%{name: "Alicia"})
    assert alicia.name == "Alicia"
    assert alicia.identity.role == "Research Assistant"
  end

  test "module API: update, save and retrieve through the adapter" do
    {:ok, alice} = AliceAssistant.new()

    {:ok, alice} =
      AliceAssistant.update(alice, %{
        memory: %{entries: [%{content: "User is learning Elixir", importance: 0.8}], capacity: 100}
      })

    assert alice.version == 2
    {:ok, _} = AliceAssistant.save(alice)

    {:ok, retrieved} = Memory.get(AliceAssistant.definition(), alice.id)
    assert retrieved.name == "Alice"
    assert length(retrieved.memory.entries) == 1
  end

  test "module API: renders every section to a prompt and a valid context" do
    {:ok, alice} = AliceAssistant.new()

    prompt = AliceAssistant.to_system_prompt(alice)

    for expected <- [
          "# Character: Alice",
          "curious AI assistant",
          "## Identity",
          "Research Assistant",
          "## Personality",
          "curious (high)",
          "accuracy",
          "## Voice",
          "Warm",
          "## Knowledge",
          "Elixir",
          "## Instructions",
          "cite sources"
        ] do
      assert prompt =~ expected
    end

    context = AliceAssistant.to_context(alice)
    assert {:ok, _} = ReqLLM.Context.validate(context)
    assert [%{role: :system}] = context.messages
  end
end
