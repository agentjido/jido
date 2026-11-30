defmodule Jido.Persistence.AgentStateTest do
  use ExUnit.Case, async: true

  alias Jido.Agent

  test "checkpoint restore rejects missing defaults and preserves nullable nil" do
    schema =
      Zoi.object(
        %{
          nested:
            Zoi.object(%{count: Zoi.integer() |> Zoi.nullable() |> Zoi.default(3)}, unrecognized_keys: :preserve)
            |> Zoi.default(%{})
        },
        unrecognized_keys: :preserve
      )

    agent =
      Agent.define!(%{name: "restore_defaults", schema: schema})
      |> Agent.instantiate!(id: Jido.Id.uuid7())

    assert {:ok, stored_nil} = Jido.Agent.Validation.transition(agent, %{nested: %{count: nil}})
    assert {:ok, checkpoint} = Jido.Persistence.snapshot(stored_nil)
    assert {:ok, ^stored_nil} = Jido.Persistence.restore(checkpoint)

    for state <- [%{}, %{nested: %{}}] do
      assert {:error, %{__exception__: true}} =
               Jido.Persistence.restore(%{checkpoint | agent: %{checkpoint.agent | state: state}})
    end
  end

  test "input empty values do not remove stored nullable nil" do
    schema =
      Zoi.object(%{count: Zoi.integer() |> Zoi.nullable() |> Zoi.default(nil)},
        empty_values: [nil],
        unrecognized_keys: :preserve
      )

    agent =
      Agent.define!(%{name: "empty_nil", schema: schema})
      |> Agent.instantiate!(id: Jido.Id.uuid7())

    assert agent.state === %{count: nil}
    assert Agent.validate(agent) === {:ok, agent}
    assert Jido.Agent.Validation.transition(agent, agent.state) === {:ok, agent}
    assert {:ok, checkpoint} = Jido.Persistence.snapshot(agent)
    assert {:ok, ^agent} = Jido.Persistence.restore(checkpoint)
  end
end
