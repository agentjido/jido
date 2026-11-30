defmodule Jido.Examples.ChildLifecycle do
  @moduledoc "A durable worker whose logical identity is separate from its activation."

  use Jido.Agent, name: "example_child_lifecycle"

  state do
    schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/examples/multi_agent/child_lifecycle"

    route "examples.multi_agent.children.increment", as: :increment do
      action _input, context: context do
        {:ok, %{context.agent_state | count: context.agent_state.count + 1}}
      end
    end
  end
end
