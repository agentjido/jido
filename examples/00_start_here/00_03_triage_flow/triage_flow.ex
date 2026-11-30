defmodule Jido.Examples.StartHere.TriageExpense.Submit do
  @moduledoc false

  use Jido.Action,
    name: "start_here_triage_submit",
    schema:
      Zoi.object(
        %{
          report_id: Zoi.string() |> Zoi.min(1),
          amount_cents: Zoi.integer() |> Zoi.min(1)
        },
        unrecognized_keys: :preserve
      )

  @impl true
  def run(input, _context), do: {:ok, Map.put(input, :status, :submitted)}
end

defmodule Jido.Examples.StartHere.TriageExpense do
  @moduledoc "Submits and classifies one expense with a deterministic Flow."

  use Jido.Flow,
    name: "start_here_triage_expense",
    schema:
      Zoi.object(
        %{
          report_id: Zoi.string() |> Zoi.min(1),
          amount_cents: Zoi.integer() |> Zoi.min(1)
        },
        unrecognized_keys: :preserve
      ),
    output_schema:
      Zoi.object(
        %{
          report_id: Zoi.string(),
          amount_cents: Zoi.integer(),
          status: Zoi.enum([:submitted]),
          review: Zoi.enum([:automatic, :manual])
        },
        unrecognized_keys: :preserve
      )

  flow do
    step "submit",
      action: Jido.Examples.StartHere.TriageExpense.Submit,
      params: %{report_id: input(:report_id), amount_cents: input(:amount_cents)}

    step "classify", expense <- result("submit") do
      review = if expense.amount_cents >= 50_000, do: :manual, else: :automatic
      {:ok, Map.put(expense, :review, review)}
    end

    output result("classify")
  end
end
