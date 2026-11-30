defmodule Jido.Examples.StartHere.HostedExpense do
  @moduledoc "Runs expense triage as a supervised AgentServer Turn."

  use Jido.Agent,
    name: "start_here_hosted_expense",
    description: "Hosts one expense submission"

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
    signal_source "/examples/start_here/hosted_expense"

    route "examples.start_here.hosted.submit",
          Jido.Examples.StartHere.HostedExpense.Triage,
          as: :submit
  end
end

defmodule Jido.Examples.StartHere.HostedExpense.Triage do
  @moduledoc false

  use Jido.Flow,
    name: "start_here_hosted_expense_triage",
    schema:
      Zoi.object(
        %{
          report_id: Zoi.string() |> Zoi.min(1),
          amount_cents: Zoi.integer() |> Zoi.min(1)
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
