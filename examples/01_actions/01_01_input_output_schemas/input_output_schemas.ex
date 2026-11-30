defmodule Jido.Examples.Actions.InputOutputSchemas.NormalizeProfile do
  use Jido.Action,
    name: "example_action_normalize_profile",
    schema:
      Zoi.object(
        %{
          name: Zoi.string() |> Zoi.min(1),
          age: Zoi.integer() |> Zoi.min(0)
        },
        unrecognized_keys: :preserve
      ),
    output_schema:
      Zoi.object(
        %{
          display_name: Zoi.string() |> Zoi.min(1),
          adult?: Zoi.boolean()
        },
        unrecognized_keys: :preserve
      )

  @impl true
  def run(%{name: name, age: age}, _context) do
    {:ok, %{display_name: name |> String.trim() |> String.upcase(), adult?: age >= 18}}
  end
end
