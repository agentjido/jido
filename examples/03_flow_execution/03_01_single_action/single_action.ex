defmodule Jido.Examples.Execution.SingleAction.Add do
  use Jido.Action,
    name: "example_exec_single_action_add",
    schema: Zoi.object(%{value: Zoi.integer(), amount: Zoi.integer()}, unrecognized_keys: :preserve),
    output_schema: Zoi.object(%{value: Zoi.integer()}, unrecognized_keys: :preserve)

  @impl true
  def run(%{value: value, amount: amount}, _context), do: {:ok, %{value: value + amount}}
end
