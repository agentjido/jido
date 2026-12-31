defmodule Jido.Character.RendererConfigTest do
  # Changes global application config, so it cannot run concurrently.
  use Covenant.Case, component: "jido.plugin.character", async: false
  @moduletag obligation: "jido.plugin.character.I3"

  alias Jido.Character.Test.CustomRendererCharacter
  alias Jido.Character.Test.OptsCharacter
  alias Jido.Character.Test.OptsRenderer
  alias Jido.Character.Test.SimpleCharacter

  defmodule GlobalRenderer do
    @behaviour Jido.Character.Renderer

    @impl true
    def to_system_prompt(char, opts), do: "global:#{char.name}:#{inspect(opts)}"
  end

  setup do
    previous = for app <- [:jido, :jido_character], do: {app, Application.fetch_env(app, Jido.Character.Renderer)}
    Application.delete_env(:jido, Jido.Character.Renderer)

    Application.put_env(:jido_character, Jido.Character.Renderer,
      renderer: GlobalRenderer,
      renderer_opts: [tone: :global]
    )

    on_exit(fn ->
      Enum.each(previous, fn
        {app, :error} -> Application.delete_env(app, Jido.Character.Renderer)
        {app, {:ok, value}} -> Application.put_env(app, Jido.Character.Renderer, value)
      end)
    end)
  end

  test "core settings override the legacy key and never change the Agent profile" do
    Application.put_env(:jido, Jido.Character.Renderer, renderer: OptsRenderer, renderer_opts: [tone: :core])
    char = SimpleCharacter.new!()
    assert SimpleCharacter.to_system_prompt(char) == inspect(tone: :core)
    assert {:ok, "# Character: Simple" <> _} = Jido.Character.Plugin.prepare(%{plugin_state: char}, [])
  end

  test "module without a renderer uses the global renderer" do
    {:ok, char} = SimpleCharacter.new()

    assert SimpleCharacter.to_system_prompt(char) == "global:Simple:[tone: :global]"

    assert %ReqLLM.Context{messages: [message]} = SimpleCharacter.to_context(char)
    assert [%{text: "global:Simple:[tone: :global]"}] = message.content
  end

  test "module renderer outranks the global renderer" do
    {:ok, char} = CustomRendererCharacter.new()

    assert CustomRendererCharacter.to_system_prompt(char) == "Module: CustomRendered"
  end

  test "the first call uses the optional context callback of an unloaded renderer" do
    renderer = Jido.Character.Test.ColdRenderer
    :code.delete(renderer)
    :code.purge(renderer)
    refute function_exported?(renderer, :to_context, 2)
    context = SimpleCharacter.to_context(SimpleCharacter.new!(), renderer: renderer)
    assert [%{content: [%{text: "custom context"}]}] = context.messages
  end

  test "per-call renderer outranks the global renderer" do
    {:ok, char} = SimpleCharacter.new()

    assert SimpleCharacter.to_system_prompt(char, renderer: Jido.Character.Context.Renderer) =~
             "# Character: Simple"
  end

  describe "module renderer options (#54, #58)" do
    test "per-call renderer_opts merge over the module's" do
      {:ok, char} = OptsCharacter.new()

      assert OptsCharacter.to_system_prompt(char, renderer_opts: [depth: 2]) ==
               inspect(depth: 2, format: :compact, tone: :global)
    end

    test "a per-call renderer does not receive the module's renderer_opts" do
      {:ok, char} = OptsCharacter.new()

      assert SimpleCharacter.to_system_prompt(char, renderer: OptsRenderer) == inspect(tone: :global)
      assert OptsCharacter.to_system_prompt(char, renderer: GlobalRenderer) == "global:Opts:[tone: :global]"
    end

    test "renderer/0 reports the renderer the module uses" do
      assert SimpleCharacter.renderer() == GlobalRenderer
      assert OptsCharacter.renderer() == OptsRenderer
    end
  end
end
