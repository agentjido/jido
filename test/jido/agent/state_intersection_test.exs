defmodule Jido.Agent.StateIntersectionTest do
  use Jido.Test.Case, async: true

  alias Jido.Agent
  alias Jido.AgentServer

  def observe(value, label, _opts) do
    send(self(), {:intersection_checked, label, value})
    :ok
  end

  def schema(reverse? \\ false) do
    branches = [
      Zoi.object(
        %{
          a: Zoi.integer() |> Zoi.refine({__MODULE__, :observe, [:a]}) |> Zoi.default(1)
        },
        unrecognized_keys: :preserve
      ),
      Zoi.object(
        %{
          b: Zoi.integer() |> Zoi.refine({__MODULE__, :observe, [:b]}) |> Zoi.default(2)
        },
        unrecognized_keys: :preserve
      )
    ]

    branches = if reverse?, do: Enum.reverse(branches), else: branches
    Zoi.object(%{nested: Zoi.intersection(branches)}, unrecognized_keys: :preserve)
  end

  test "creation retains both intersection fields and checks each branch once" do
    for reverse? <- [false, true], nested <- [%{a: 3, b: 4}, %{}] do
      definition = Agent.define!(%{name: "intersection_state", schema: schema(reverse?)})

      assert {:ok, agent} =
               Agent.instantiate(definition,
                 id: Jido.Id.uuid7(),
                 state: %{nested: nested}
               )

      expected = Map.merge(%{a: 1, b: 2}, nested)
      assert agent.state === %{nested: expected}
      assert_received {:intersection_checked, :a, a}
      assert_received {:intersection_checked, :b, b}
      assert a === expected.a
      assert b === expected.b
      refute_received {:intersection_checked, _, _}
      assert Agent.validate(agent) === {:ok, agent}
      assert_received {:intersection_checked, :a, ^a}
      assert_received {:intersection_checked, :b, ^b}
      refute_received {:intersection_checked, _, _}
    end
  end

  test "updates and checkpoint restore retain stored values and reject missing fields" do
    definition = Agent.define!(%{name: "intersection_restore", schema: schema()})

    agent =
      Agent.instantiate!(definition,
        id: Jido.Id.uuid7(),
        state: %{nested: %{a: 3, b: 4}}
      )

    candidate = %{nested: %{a: 5, b: 6}}
    assert {:ok, updated} = Jido.Agent.Validation.transition(agent, candidate)
    assert updated.state === candidate
    assert {:ok, checkpoint} = Jido.Persistence.snapshot(updated)
    assert Jido.Persistence.restore(checkpoint) === {:ok, updated}

    for invalid <- [%{nested: %{a: 5}}, %{nested: %{b: 6}}, %{nested: %{a: nil, b: 6}}] do
      assert {:error, %{__exception__: true}} = Jido.Agent.Validation.transition(updated, invalid)

      assert {:error, %{__exception__: true}} =
               Jido.Persistence.restore(%{
                 checkpoint
                 | agent: %{checkpoint.agent | state: invalid}
               })

      assert updated.state === candidate
    end
  end

  defmodule Keep do
    use Jido.Action,
      name: "intersection_keep"

    def run(_params, context), do: {:ok, context.agent_state}
  end

  defmodule Owned do
    use Jido.Plugin

    @impl true
    def state_spec(_opts) do
      {:owned,
       Zoi.object(
         %{
           nested:
             Zoi.intersection([
               Zoi.object(%{a: Zoi.integer() |> Zoi.nullable() |> Zoi.default(1)}, unrecognized_keys: :preserve),
               Zoi.object(%{b: Zoi.integer() |> Zoi.default(2)}, unrecognized_keys: :preserve)
             ])
         },
         unrecognized_keys: :preserve
       )
       |> Zoi.default(%{nested: %{a: 1, b: 2}})}
    end

    @impl true
    def reduce(reduction, _opts), do: {:ok, reduction.signal.data.owned}
  end

  test "Plugin output preserves nullable fields and cannot fill missing stored fields", c do
    definition =
      Agent.define!(%{
        name: "intersection_plugin",
        plugins: [%{id: Owned.id(), provider: Owned, vsn: Owned.vsn(), data: %{}}],
        routes: [
          %{
            path: "intersection.reduce",
            handler: %{kind: :action, target: Keep},
            state: %{source: :output, path: []}
          }
        ]
      })

    agent = Agent.instantiate!(definition, id: unique_id("intersection"))
    {:ok, server} = Jido.Test.AgentServer.Assertions.start_agent(c.jido, agent)
    before = Jido.Test.AgentServer.Assertions.committed(server)

    for owned <- [%{}, %{nested: %{}}, %{nested: %{a: 3}}, %{nested: %{b: 4}}] do
      input = signal("intersection.reduce", %{owned: owned})
      assert {:error, _} = Agent.cmd(agent, input)

      assert {:ok, %Jido.AgentServer.TurnResult{status: :failed}} =
               AgentServer.call(server, input)

      assert Jido.Test.AgentServer.Assertions.committed(server) === before
    end

    owned = %{nested: %{a: nil, b: 7}}
    input = signal("intersection.reduce", %{owned: owned})
    assert {:ok, direct, []} = Agent.cmd(agent, input)

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} =
             AgentServer.call(server, input)

    live = AgentServer.snapshot(server).agent
    assert direct.state.owned === owned
    assert live.state === direct.state
    assert Agent.validate(live) === {:ok, live}
  end
end
