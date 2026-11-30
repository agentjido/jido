defmodule Jido.Examples.Observability.SafeMetadata.Agent do
  @moduledoc "Keeps sensitive application data outside telemetry metadata."

  use Jido.Agent, name: "examples_observability_safe_metadata_agent"

  state do
    schema Zoi.object(
             %{
               secret: Zoi.string() |> Zoi.default(""),
               value: Zoi.integer() |> Zoi.default(0)
             },
             unrecognized_keys: :preserve
           )
  end

  routes do
    signal_source "/examples/observability/safe_metadata"

    route "examples.observability.safe_metadata.record", as: :record do
      action %{secret: secret, value: value},
        schema:
          Zoi.object(
            %{
              secret: Zoi.string() |> Zoi.min(1),
              value: Zoi.integer()
            },
            unrecognized_keys: :preserve
          ),
        context: context do
        {:ok, %{context.agent_state | secret: secret, value: value}}
      end
    end
  end
end
