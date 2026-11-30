defmodule Jido.Examples.DistributedAgents.Counter do
  @moduledoc "A shared counter for the distributed Agent examples."

  alias Jido.Signal

  use Jido.Agent, name: "distributed_counter"

  state do
    schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    route "examples.distribution.counter.add", as: :add do
      action %{by: by},
        schema: Zoi.object(%{by: Zoi.integer()}, unrecognized_keys: :preserve),
        context: context do
        {:ok, %{context.agent_state | count: context.agent_state.count + by}}
      end
    end
  end

  @doc "Builds a Signal that adds to the counter."
  def add(by), do: Signal.new!("examples.distribution.counter.add", %{by: by}, source: "/examples/distribution/counter")
end
