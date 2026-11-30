defmodule Jido.Examples.Worker do
  @moduledoc "A durable worker that records one correlated calculation per Turn."

  use Jido.Agent, name: "example_worker"

  state do
    schema Zoi.object(
             %{
               completed: Zoi.list(Zoi.map(unrecognized_keys: :preserve)) |> Zoi.default([])
             },
             unrecognized_keys: :preserve
           )
  end

  routes do
    signal_source "/examples/multi_agent/worker"

    route "examples.multi_agent.worker.calculate", as: :calculate do
      action input,
        schema:
          Zoi.object(
            %{
              request_id: Zoi.string() |> Zoi.min(1),
              value: Zoi.integer()
            },
            unrecognized_keys: :preserve
          ),
        context: context do
        result = %{request_id: input.request_id, value: input.value * 2}
        {:ok, %{completed: context.agent_state.completed ++ [result]}}
      end
    end
  end
end
