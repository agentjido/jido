defmodule Jido.Examples.Topology.Cell do
  @moduledoc "A small Agent for topology startup, ownership, and Bus examples."

  use Jido.Agent, name: "topology_cell"

  state do
    schema Zoi.object(
             %{
               label: Zoi.string() |> Zoi.default("cell"),
               received: Zoi.integer() |> Zoi.default(0),
               total: Zoi.integer() |> Zoi.default(0)
             },
             unrecognized_keys: :preserve
           )
  end

  routes do
    signal_source "/examples/topology/cell"

    route "examples.topology.cell.work", as: :work do
      action %{value: value},
        schema: Zoi.object(%{value: Zoi.integer()}, unrecognized_keys: :preserve),
        context: context do
        {:ok,
         %{
           context.agent_state
           | received: context.agent_state.received + 1,
             total: context.agent_state.total + value
         }}
      end
    end
  end
end
