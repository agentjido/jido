defmodule Jido.Examples.StartHere.RoutedExpense do
  @moduledoc "Routes one expense Signal to a pure triage Flow."

  use Jido.Agent,
    name: "start_here_routed_expense",
    description: "Routes one expense submission"

  state do
    schema Zoi.object(
             %{
               report_id: Zoi.string() |> Zoi.default(""),
               amount_cents: Zoi.integer() |> Zoi.min(0) |> Zoi.default(0),
               status: Zoi.enum([:draft, :submitted]) |> Zoi.default(:draft),
               review: Zoi.enum([:none, :automatic, :manual]) |> Zoi.default(:none)
             },
             unrecognized_keys: :preserve
           )
  end

  routes do
    signal_source "/examples/start_here/routed_expense"

    route "examples.start_here.expense.submit",
          Jido.Examples.StartHere.RoutedExpense.Triage,
          as: :submit
  end
end

defmodule Jido.Examples.StartHere.RoutedExpense.Triage do
  @moduledoc false

  use Jido.Flow,
    name: "start_here_routed_expense_triage",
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
    step "triage", expense <- input() do
      review = if expense.amount_cents >= 50_000, do: :manual, else: :automatic
      {:ok, Map.merge(expense, %{status: :submitted, review: review})}
    end

    output result("triage")
  end
end
