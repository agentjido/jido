defmodule Jido.Examples.CausalTrace do
  @moduledoc "Shows one causal trace across a routed Agent Turn."

  use Jido.Agent, name: "example_causal_trace"

  state do
    schema Zoi.object(%{results: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{})},
             unrecognized_keys: :preserve
           )
  end

  routes do
    signal_source "/examples/runtime/causal_trace"

    route "examples.runtime.causal_trace.compute", as: :compute do
      action %{value: value},
        schema: Zoi.object(%{value: Zoi.integer()}, unrecognized_keys: :preserve),
        context: context do
        {:ok, %{context.agent_state | results: %{left: value * 2, right: value * 2}}}
      end
    end
  end
end
