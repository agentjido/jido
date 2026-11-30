defmodule Jido.Examples.PureCounter do
  @moduledoc "Evaluates one Agent Turn without a process or state commit."

  use Jido.Agent, name: "pure_execution_counter"

  state do
    schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/examples/agents/pure-counter"

    route "examples.agents.pure_counter.add", as: :add do
      action %{amount: amount},
        schema: Zoi.object(%{amount: Zoi.integer()}, unrecognized_keys: :preserve),
        context: context do
        {:ok, %{context.agent_state | count: context.agent_state.count + amount}}
      end
    end
  end
end
