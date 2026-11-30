defmodule Jido.Examples.Compilation.InputsAndOutput.Total do
  use Jido.Action,
    name: "example_inputs_output_total",
    schema: Zoi.object(%{left: Zoi.integer(), right: Zoi.integer()}, unrecognized_keys: :preserve),
    output_schema: Zoi.object(%{total: Zoi.integer()}, unrecognized_keys: :preserve)

  @impl true
  def run(params, _context), do: {:ok, %{total: params.left + params.right}}
end

defmodule Jido.Examples.Compilation.InputsAndOutput do
  use Jido.Flow,
    name: "example_inputs_and_output",
    schema: Zoi.object(%{left: Zoi.integer(), right: Zoi.integer()}, unrecognized_keys: :preserve),
    output_schema: Zoi.object(%{answer: Zoi.integer()}, unrecognized_keys: :preserve)

  alias Jido.Examples.Compilation.InputsAndOutput.Total

  flow do
    step "total",
      action: Total,
      params: %{left: input(:left), right: input(:right)}

    output %{answer: result("total", :total)}
  end
end
