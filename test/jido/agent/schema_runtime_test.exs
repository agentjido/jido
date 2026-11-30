defmodule Jido.Agent.SchemaRuntimeTest do
  use Covenant.Case, component: "jido.agent", async: true

  alias Jido.Agent

  @tag obligation: ["jido.agent.I8", "jido.agent.I9"]
  test "container defaults are checked during creation and never filled in stored state" do
    for container <- [
          Zoi.list(Zoi.object(%{count: Zoi.integer() |> Zoi.default(1)}, unrecognized_keys: :preserve)),
          Zoi.map(Zoi.string(), Zoi.object(%{count: Zoi.integer() |> Zoi.default(1)}, unrecognized_keys: :preserve),
            unrecognized_keys: :preserve
          )
        ] do
      input = if Jido.Schema.kind(container) == :array, do: [%{}], else: %{"item" => %{}}
      expected = if is_list(input), do: [%{count: 1}], else: %{"item" => %{count: 1}}

      definition =
        Agent.define!(%{name: "containers", schema: Zoi.object(%{items: container}, unrecognized_keys: :preserve)})

      assert {:ok, agent} = Agent.instantiate(definition, id: "one", state: %{items: input})
      assert agent.state == %{items: expected}
      assert Agent.validate(agent) == {:ok, agent}
      assert {:error, _} = Jido.Agent.Validation.transition(agent, %{items: input})
    end
  end

  @tag obligation: ["jido.agent.I8", "jido.agent.I9"]
  test "discriminated union defaults cannot bypass validation" do
    for default <- [1, "invalid"] do
      union =
        Zoi.discriminated_union(:kind, [
          Zoi.object(%{kind: Zoi.literal(:count), count: Zoi.integer() |> Zoi.default(default)},
            unrecognized_keys: :preserve
          ),
          Zoi.object(%{kind: Zoi.literal(:text), text: Zoi.string()}, unrecognized_keys: :preserve)
        ])

      definition = Agent.define!(%{name: "union", schema: Zoi.object(%{item: union}, unrecognized_keys: :preserve)})
      result = Agent.instantiate(definition, id: "one", state: %{item: %{kind: :count}})

      if is_integer(default) do
        assert {:ok, agent} = result
        assert agent.state == %{item: %{kind: :count, count: 1}}
        assert {:error, _} = Jido.Agent.Validation.transition(agent, %{item: %{kind: :count}})
      else
        assert {:error, _} = result
      end
    end
  end

  @tag obligation: ["jido.agent.I8", "jido.agent.I9"]
  test "keyword defaults are checked with Hex Zoi" do
    for default <- [1, "invalid"] do
      definition =
        Agent.define!(%{
          name: "keyword",
          schema:
            Zoi.object(
              %{
                options:
                  Zoi.keyword([count: Zoi.integer() |> Zoi.default(default)], unrecognized_keys: :preserve)
                  |> Zoi.default([])
              },
              unrecognized_keys: :preserve
            )
        })

      result = Agent.instantiate(definition, id: "one")

      if is_integer(default) do
        assert {:ok, agent} = result
        assert agent.state == %{options: [count: 1]}
        assert {:error, _} = Jido.Agent.Validation.transition(agent, %{options: []})
      else
        assert {:error, _} = result
      end
    end
  end
end
