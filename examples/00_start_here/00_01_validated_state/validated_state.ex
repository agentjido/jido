defmodule Jido.Examples.StartHere.ValidatedExpense do
  @moduledoc "A portable expense record with validated state and defaults."

  use Jido.Agent,
    name: "start_here_validated_expense",
    description: "Keeps one expense request"

  state do
    schema Zoi.object(%{
             report_id: Zoi.string() |> Zoi.default(""),
             amount_cents: Zoi.integer() |> Zoi.min(0) |> Zoi.default(0),
             status:
               Zoi.enum([:draft, :submitted, :approved, :rejected])
               |> Zoi.default(:draft)
           })
  end
end
