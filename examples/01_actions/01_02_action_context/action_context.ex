defmodule Jido.Examples.Actions.ActionContext.CalculateQuote do
  use Jido.Action,
    name: "example_action_calculate_quote",
    schema: Zoi.object(%{subtotal_cents: Zoi.integer() |> Zoi.min(0)}, unrecognized_keys: :preserve),
    output_schema:
      Zoi.object(
        %{
          subtotal_cents: Zoi.integer(),
          tax_cents: Zoi.integer(),
          total_cents: Zoi.integer()
        },
        unrecognized_keys: :preserve
      )

  @impl true
  def run(%{subtotal_cents: subtotal}, %{tax_basis_points: basis_points}) do
    tax = div(subtotal * basis_points, 10_000)
    {:ok, %{subtotal_cents: subtotal, tax_cents: tax, total_cents: subtotal + tax}}
  end

  def run(_params, _context) do
    {:error, Jido.Error.validation_error("tax_basis_points context is required")}
  end
end
