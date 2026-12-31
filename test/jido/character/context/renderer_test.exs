defmodule Jido.Character.Context.RendererTest do
  use Covenant.Case, component: "jido.plugin.character", async: true
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character.Context.Renderer
  alias ReqLLM.Context
  alias ReqLLM.Message

  describe "to_system_prompt/2" do
    test "renders each section" do
      cases = [
        {%{name: "Alex"}, ["# Character: Alex"], []},
        {%{}, ["# Character: Unnamed Character"], []},
        {%{description: "A curious research assistant"}, ["A curious research assistant"], []},
        {%{
           identity: %{
             role: "Research Assistant",
             age: "30s",
             background: "Former academic",
             facts: ["Has a PhD", "Worked at three startups"]
           }
         },
         [
           "## Identity",
           "- Role: Research Assistant",
           "- Age: 30s",
           "- Background: Former academic",
           "- Has a PhD",
           "- Worked at three startups"
         ], []},
        {%{
           personality: %{
             traits: [
               %{name: "curious", intensity: 0.9},
               %{name: "methodical", intensity: 0.6},
               %{name: "patient", intensity: 0.4}
             ],
             values: ["accuracy", "clarity"],
             quirks: ["Often uses analogies", "Asks clarifying questions"]
           }
         },
         [
           "## Personality",
           "Traits: curious (high), methodical (moderate), patient (low)",
           "Values: accuracy, clarity",
           "Quirks:",
           "- Often uses analogies",
           "- Asks clarifying questions"
         ], []},
        {%{personality: %{traits: ["curious", "methodical"]}}, ["Traits: curious, methodical"], []},
        {%{
           voice: %{
             tone: :warm,
             style: "Conversational but precise.",
             vocabulary: :conversational,
             expressions: ["Well, actually...", "Here's the thing..."]
           }
         },
         [
           "## Voice",
           "Tone: Warm",
           "Style: Conversational but precise",
           "Vocabulary: Conversational",
           "Expressions: Well, actually..., Here's the thing..."
         ], []},
        {%{knowledge: [%{content: "Expert in Elixir", category: "skills"}, %{content: "General programming"}]},
         ["## Knowledge", "- Expert in Elixir (skills)", "- General programming"], ["()"]},
        {%{instructions: ["Always cite sources", "Ask for clarification"]},
         ["## Instructions", "- Always cite sources", "- Ask for clarification"], []},
        {%{
           memory: %{
             entries: [
               %{content: "User prefers concise explanations", importance: 0.8},
               %{content: "User works in Elixir", importance: 0.6},
               %{content: "Unimportant detail", importance: 0.3}
             ]
           }
         }, ["## Recent Memories", "- User prefers concise explanations", "- User works in Elixir"],
         ["Unimportant detail"]},
        {%{identity: %{}, personality: %{traits: [], values: [], quirks: []}, knowledge: [], instructions: []},
         ["# Character: Unnamed Character"], ["## Identity", "## Personality", "## Knowledge", "## Instructions"]}
      ]

      for {char, expected, refuted} <- cases do
        prompt = Renderer.to_system_prompt(char)
        for fragment <- expected, do: assert(prompt =~ fragment)
        for fragment <- refuted, do: refute(prompt =~ fragment)
      end
    end
  end

  describe "to_context/2" do
    test "wraps the rendered prompt in one system message" do
      context = Renderer.to_context(%{name: "Alex", description: "A helpful assistant"})

      assert %Context{messages: [%Message{role: :system, content: parts}]} = context
      text = Enum.map_join(parts, "", & &1.text)
      assert text =~ "# Character: Alex"
      assert text =~ "A helpful assistant"
    end

    test "renders a full character to a valid context" do
      {:ok, char} =
        Jido.Character.new(%{
          name: "Bob",
          description: "Test character",
          identity: %{role: "Tester"},
          personality: %{traits: ["friendly"]},
          voice: %{tone: :casual},
          knowledge: [%{content: "Testing knowledge"}],
          instructions: ["Be helpful"]
        })

      assert %Context{messages: [%Message{role: :system}]} = Renderer.to_context(char)
    end
  end
end
