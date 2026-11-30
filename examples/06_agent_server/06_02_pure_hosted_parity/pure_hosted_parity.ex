defmodule Jido.Examples.AgentServer.PureHostedParity.Counter do
  use Jido.Agent,
    name: "example_pure_hosted_parity",
    description: "Counts one command and returns a correlated reply"

  state do
    schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/examples/agent-server/parity"

    route "examples.agent_server.parity.increment", as: :increment do
      action %{amount: amount},
        schema: Zoi.object(%{amount: Zoi.integer()}, unrecognized_keys: :preserve),
        output_schema:
          Zoi.object(
            %{
              state: Zoi.object(%{count: Zoi.integer()}, unrecognized_keys: :preserve),
              reply: Zoi.object(%{count: Zoi.integer()}, unrecognized_keys: :preserve)
            },
            unrecognized_keys: :preserve
          ),
        context: context do
        state = %{context.agent_state | count: context.agent_state.count + amount}
        {:ok, %{state: state, reply: %{count: state.count}}}
      end

      state(from: output(:state))
      reply("examples.agent_server.parity.incremented", from: output(:reply))
    end
  end
end
