defmodule Jido.Examples.Actions.ErrorsAndOutputValidation.CheckShipment do
  use Jido.Action,
    name: "example_action_check_shipment",
    schema: Zoi.object(%{weight_kg: Zoi.integer() |> Zoi.min(1)}, unrecognized_keys: :preserve),
    output_schema: Zoi.object(%{status: Zoi.enum([:accepted])}, unrecognized_keys: :preserve)

  @impl true
  def run(_params, %{mode: :reject}) do
    {:error, Jido.Error.execution_error("carrier rejected the shipment")}
  end

  def run(_params, %{mode: :invalid_output}), do: {:ok, %{status: :unknown}}
  def run(_params, _context), do: {:ok, %{status: :accepted}}
end
