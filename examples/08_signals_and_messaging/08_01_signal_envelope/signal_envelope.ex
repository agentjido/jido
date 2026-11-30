defmodule Jido.Examples.Signals.SignalEnvelope.OrderSubmitted do
  use Jido.Signal,
    type: "examples.orders.submitted",
    default_source: "/examples/orders",
    datacontenttype: "application/json",
    schema:
      Zoi.object(
        %{
          "order_id" => Zoi.string() |> Zoi.min(1),
          "total_cents" => Zoi.integer() |> Zoi.min(0)
        },
        unrecognized_keys: :preserve
      )
end
