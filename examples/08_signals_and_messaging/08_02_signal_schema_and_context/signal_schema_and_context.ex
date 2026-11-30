defmodule Jido.Examples.Signals.SignalSchemaAndContext.TenantRequest do
  use Jido.Signal,
    type: "examples.requests.created",
    default_source: "/examples/requests",
    schema:
      Zoi.object(
        %{
          request_id: Zoi.string() |> Zoi.min(1),
          operation: Zoi.enum([:read, :write])
        },
        unrecognized_keys: :preserve
      )

  def new_for_tenant!(data, tenant_id) do
    signal = new!(data)
    {:ok, signal} = Jido.Signal.Context.put(signal, "tenantid", tenant_id)
    signal
  end
end
