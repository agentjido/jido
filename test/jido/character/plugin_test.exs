defmodule Jido.Character.PluginTest do
  use Covenant.Case, component: "jido.plugin.character", async: true

  alias Jido.{Agent, AgentServer, Character, Persistence, Signal}
  alias Jido.Character.Plugin
  alias Jido.Test.AgentServer.Registry

  defmodule Ada do
    use Jido.Character,
      defaults: %{
        name: "Ada",
        identity: %{role: "Research scientist", age: 28, age_days: 0},
        personality: %{traits: [%{name: "curious", intensity: 0.9}], values: ["Accuracy"]},
        voice: %{style: "Concise"},
        instructions: ["Cite the evidence."]
      }
  end

  defmodule Scientist do
    use Jido.Agent, name: "scientist"
    use Jido.Character.DSL

    character do
      name "Ada"

      identity do
        role "Research scientist"
        age 28
        age_days 0
      end

      personality do
        trait "curious", intensity: 0.9
        value "Accuracy"
      end

      voice do
        style "Concise"
      end

      instruction "Cite the evidence."
    end
  end

  defmodule FromTemplate do
    use Jido.Agent, name: "from_template"
    use Jido.Character.DSL
    character Ada
  end

  defmodule FromMap do
    use Jido.Agent, name: "from_map", plugins: [{Jido.Character.Plugin, %{name: "Ada"}}]
  end

  @trusted [context: %{allow_character_change: true}]

  defp signal(type, data),
    do: Signal.new!("jido.character." <> type, data, source: "/test", time: "2026-12-31T12:00:00Z")

  @tag obligation: "jido.plugin.character.I1"
  test "all declarations store portable attributes and create separate instances" do
    definition = Scientist.definition()
    assert definition.plugins == FromTemplate.definition().plugins
    assert [%{provider: Plugin, data: attrs}] = definition.plugins
    assert attrs == Ada.defaults()
    assert FromMap.instantiate!(id: "third").state.character.name == "Ada"
    catalog = Registry.for(definition)
    assert {:ok, json} = Registry.encode_json(definition, catalog)
    assert {:ok, ^definition} = Registry.decode_json(json, catalog)
    first = Scientist.instantiate!(id: "first")
    second = Scientist.instantiate!(id: "second")
    refute first.state.character.id == second.state.character.id
    assert Jido.Id.uuid7?(first.state.character.id)
    assert %DateTime{} = second.state.character.created_at
    assert Scientist.instantiate!(id: "given", state: first.state).state == first.state
  end

  @tag obligation: "jido.plugin.character.I4"
  test "the prepared profile omits private data" do
    character =
      Ada.new!(%{
        description: "private",
        identity: %{background: "private", facts: ["private"]},
        memory: %{entries: [%{content: "private"}]},
        knowledge: [%{content: "private"}],
        extensions: %{note: "private"},
        voice: %{expressions: ["private"]}
      })

    assert {:ok, profile} = Plugin.prepare(%{plugin_state: character}, [])

    for text <- ["Ada", "Research scientist", "curious", "Accuracy", "Concise", "Cite the evidence."] do
      assert profile =~ text
    end

    refute profile =~ "private"
    assert Character.to_system_prompt(character) =~ "private"
  end

  @tag obligation: "jido.plugin.character.I1"
  test "rejects invalid map and block declarations at authoring time" do
    for attrs <- [%{identity: %{rol: "typo"}}, %{name: 1}, %{id: "fixed"}, %{voice: %{tone: :unknown}}] do
      assert {:error, _} = Plugin.normalize(attrs)
    end

    for {body, error} <- [
          {"name 42", ~r/Invalid Character/},
          {"nmae \"Ada\"", ~r/nmae/},
          {"name \"A\"; name \"B\"", ~r/duplicate character field/},
          {"name \"A\" end; character do name \"B\"", ~r/duplicate character declaration/}
        ] do
      assert_raise CompileError, error, fn ->
        Code.compile_string("""
        defmodule BadCharacterAgent do
          use Jido.Agent, name: "bad"
          use Jido.Character.DSL
          character do #{body} end
        end
        """)
      end
    end
  end

  @tag obligation: "jido.plugin.character.I1"
  test "a nested authoring error points to the offending line" do
    error =
      assert_raise CompileError, fn ->
        Code.compile_string(
          """
          defmodule BadCharacterTrait do
            use Jido.Agent, name: "bad_trait"
            use Jido.Character.DSL
            character do
              personality do
                trait "curious", intensity: 0.5
                trait "bold", intensity: 2.0
              end
            end
          end
          """,
          "bad_trait.ex"
        )
      end

    assert error.file == "bad_trait.ex"
    assert error.line == 7
    assert error.description =~ "intensity"
  end

  @tag obligation: "jido.plugin.character.I2"
  test "versioned changes use supplied time and reject failed or repeated Turns" do
    agent = Scientist.instantiate!(id: "direct")
    edit = signal("update", %{version: 1, changes: %{identity: %{role: "Engineer"}}})
    assert {:error, _} = Agent.cmd(agent, edit)
    assert {:ok, updated, []} = Agent.cmd(agent, edit, @trusted)
    assert updated.state.character.updated_at == ~U[2026-12-31 12:00:00Z]
    assert updated.state.character.identity.role == "Engineer"
    assert {:error, :character_version_mismatch} = Agent.cmd(updated, edit, @trusted)
    assert {:error, _} = Agent.cmd(updated, signal("update", %{version: 2, changes: %{name: 9}}), @trusted)
    assert {:error, _} = Agent.cmd(updated, signal("evolve", %{version: 2, days: -1}), @trusted)
    assert updated.state.character.version == 2
  end

  @tag obligation: "jido.plugin.character.I2"
  test "live Turns and direct commands agree across a checkpoint" do
    agent = Scientist.instantiate!(id: "live")
    runner = __MODULE__.Runner
    start_supervised!({Runic.Runner, name: runner, store: Jido.Persistence.ContinuationStore})
    pid = __MODULE__.Worker
    start_supervised!({AgentServer, agent: agent, runner: runner, name: pid})
    assert :ok = AgentServer.await_ready(pid)
    first = signal("evolve", %{version: 1, days: 200})
    assert {:ok, partial, []} = Agent.cmd(agent, first, @trusted)
    assert {:ok, %{status: :committed}} = AgentServer.call(pid, first, @trusted)
    assert {:ok, %{status: :failed}} = AgentServer.call(pid, first, @trusted)
    assert AgentServer.snapshot(pid).agent.state == partial.state
    source = {Persistence.ETS, [table: __MODULE__]}
    assert :ok = Persistence.create_agent(source, partial, namespace: "characters")

    assert {:ok, restored, 0} =
             Persistence.load_agent_with_revision(source, Scientist, agent.id, namespace: "characters")

    assert restored.state == partial.state
    assert {:error, :character_version_mismatch} = Agent.cmd(restored, first, @trusted)
    assert {:ok, done, []} = Agent.cmd(restored, signal("evolve", %{version: 2, days: 200}), @trusted)
    assert %{version: 3, identity: %{age: 29, age_days: 35}} = done.state.character
    assert :ok = Persistence.delete_agent(source, Scientist, agent.id, namespace: "characters")
  end
end
