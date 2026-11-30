defmodule Jido.Examples.Observability.OpenTelemetry.Agent do
  @moduledoc "Produces one Jido Turn that the host OpenTelemetry tracer observes."

  use Jido.Agent, name: "examples_observability_open_telemetry_agent"

  state do
    schema Zoi.object(%{value: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/examples/observability/open_telemetry"

    route "examples.observability.open_telemetry.record", as: :record do
      action %{value: value},
        schema: Zoi.object(%{value: Zoi.integer()}, unrecognized_keys: :preserve),
        context: context do
        {:ok, %{context.agent_state | value: value}}
      end
    end
  end
end
