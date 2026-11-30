defmodule Jido.Examples.Actions.TestingActions.ApplyDiscount do
  use Jido.Action,
    name: "example_action_apply_discount",
    schema:
      Zoi.object(
        %{
          subtotal_cents: Zoi.integer() |> Zoi.min(0),
          discount_percent: Zoi.integer() |> Zoi.min(0) |> Zoi.max(100)
        },
        unrecognized_keys: :preserve
      ),
    output_schema: Zoi.object(%{total_cents: Zoi.integer() |> Zoi.min(0)}, unrecognized_keys: :preserve)

  @impl true
  def run(%{subtotal_cents: subtotal, discount_percent: percent}, _context) do
    {:ok, %{total_cents: subtotal - div(subtotal * percent, 100)}}
  end
end
