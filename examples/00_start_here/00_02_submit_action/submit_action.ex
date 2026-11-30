defmodule Jido.Examples.StartHere.SubmitExpense do
  @moduledoc "Validates and prepares one submitted expense."

  use Jido.Action,
    name: "start_here_submit_expense",
    schema:
      Zoi.object(
        %{
          report_id: Zoi.string() |> Zoi.min(1),
          amount_cents: Zoi.integer() |> Zoi.min(1)
        },
        unrecognized_keys: :error
      ),
    output_schema:
      Zoi.object(
        %{
          report_id: Zoi.string(),
          amount_cents: Zoi.integer(),
          status: Zoi.enum([:submitted])
        },
        unrecognized_keys: :error
      )

  @impl true
  def run(input, _context), do: {:ok, Map.put(input, :status, :submitted)}
end
