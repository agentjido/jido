defmodule Jido.Examples.Observability.FailedTurn.Agent do
  @moduledoc "Validates one value before it can change committed state."

  use Jido.Agent, name: "examples_observability_failed_turn_agent"

  state do
    schema Zoi.object(%{value: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/examples/observability/failed_turn"

    route "examples.observability.failed_turn.set", as: :set do
      action %{value: value},
        schema: Zoi.object(%{value: Zoi.integer() |> Zoi.min(0)}, unrecognized_keys: :preserve),
        context: context do
        {:ok, %{context.agent_state | value: value}}
      end
    end
  end
end
