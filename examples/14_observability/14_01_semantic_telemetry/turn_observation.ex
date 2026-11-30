defmodule Jido.Examples.TurnObservation do
  @moduledoc """
  A small Agent used to compare successful and failed semantic Turn events.

  The Agent emits no application telemetry. An external EventProbe collects
  public SDK events and filters them by Agent ID.
  """

  use Jido.Agent, name: "example_turn_observation"

  state do
    schema Zoi.object(
             %{
               value: Zoi.integer() |> Zoi.default(0),
               secret: Zoi.string() |> Zoi.default("private-agent-state")
             },
             unrecognized_keys: :preserve
           )
  end

  routes do
    signal_source "/examples/runtime/observation"

    route "examples.runtime.observation.record", as: :record do
      action %{value: value},
        schema: Zoi.object(%{value: Zoi.integer()}, unrecognized_keys: :preserve),
        context: context do
        {:ok, %{context.agent_state | value: value}}
      end
    end

    route "examples.runtime.observation.missing_child", as: :send_to_missing_child do
      action %{value: value},
        schema: Zoi.object(%{value: Zoi.integer()}, unrecognized_keys: :preserve),
        context: _context do
        {:error, Jido.Error.validation_error("delivery target is not available", %{value: value})}
      end
    end
  end
end
