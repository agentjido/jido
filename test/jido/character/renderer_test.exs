defmodule Jido.Character.RendererTest do
  use Covenant.Case, component: "jido.plugin.character", async: true
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character
  alias Jido.Character.Renderer

  # A simple custom renderer for testing
  defmodule TestRenderer do
    @behaviour Jido.Character.Renderer

    @impl true
    def to_system_prompt(character, opts) do
      format = Keyword.get(opts, :format, :simple)

      case format do
        :simple -> "I am #{character.name}"
        :json -> Jason.encode!(%{name: character.name, type: "character"})
      end
    end

    @impl true
    def to_context(character, opts) do
      prompt = to_system_prompt(character, opts)
      ReqLLM.Context.new([ReqLLM.Context.system(prompt)])
    end
  end

  # A renderer that only implements to_system_prompt (to test fallback)
  defmodule MinimalRenderer do
    @behaviour Jido.Character.Renderer

    @impl true
    def to_system_prompt(character, _opts) do
      "Minimal: #{character.name}"
    end
  end

  test "defines the behaviour and defaults to the Markdown renderer" do
    assert function_exported?(Renderer, :behaviour_info, 1)
    assert Renderer.default_renderer() == Jido.Character.Context.Renderer
  end

  test "to_system_prompt/2 uses the default or the given renderer with its options" do
    {:ok, char} = Character.new(%{name: "Bob"})

    assert Renderer.to_system_prompt(char) =~ "# Character: Bob"
    assert Renderer.to_system_prompt(char, renderer: TestRenderer) == "I am Bob"

    assert Renderer.to_system_prompt(char, renderer: TestRenderer, renderer_opts: [format: :json]) ==
             ~s|{"name":"Bob","type":"character"}|

    assert Character.to_system_prompt(char, renderer: TestRenderer) == "I am Bob"
  end

  test "to_context/2 uses the default or the given renderer" do
    {:ok, char} = Character.new(%{name: "Alice"})

    assert message_text(Renderer.to_context(char)) =~ "# Character: Alice"
    assert message_text(Renderer.to_context(char, renderer: TestRenderer)) == "I am Alice"
    assert message_text(Character.to_context(char, renderer: TestRenderer)) == "I am Alice"
  end

  test "to_context/2 wraps the system prompt when the renderer has no to_context/2" do
    {:ok, char} = Character.new(%{name: "Carol"})

    assert message_text(Renderer.to_context(char, renderer: MinimalRenderer)) == "Minimal: Carol"
  end

  defp message_text(%ReqLLM.Context{messages: [%{role: :system, content: parts}]}),
    do: Enum.map_join(parts, "", & &1.text)
end
