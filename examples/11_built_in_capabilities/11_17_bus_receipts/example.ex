defmodule Jido.Examples.StockReceipts do
  @moduledoc "Add stock once per committed Bus record."

  alias Jido.Joi

  use Jido.Agent,
    name: "stock_receipts",
    plugins: [
      {Jido.Plugin.Bus.ReceiptClient,
       %{bus: :stock, path: "examples.11.17.stock.add", durable: "stock-count", start_from: :origin}}
    ]

  state do
    schema Joi.object(%{units: Joi.integer() |> Joi.default(0)})
  end

  routes do
    signal_source "/examples/11/17"

    route "examples.11.17.stock.add", as: :add do
      action %{units: n}, schema: Joi.object(%{units: Joi.integer() |> Joi.min(1)}), context: ctx do
        state = ctx.agent_state
        {:ok, %{state | units: state.units + n}}
      end
    end
  end
end
