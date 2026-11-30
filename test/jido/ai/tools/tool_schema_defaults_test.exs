defmodule Jido.AI.Tools.ToolSchemaDefaultsTest do
  use ExUnit.Case, async: true

  alias Jido.AI.Toolset

  defmodule Lookup do
    use Jido.Action,
      name: "tool_schema_defaults_lookup",
      schema:
        Zoi.object(
          %{
            order_id: Zoi.string(),
            note: Zoi.string() |> Zoi.default("none"),
            filter:
              Zoi.object(
                %{
                  status: Zoi.string(),
                  limit: Zoi.integer() |> Zoi.default(10)
                },
                unrecognized_keys: :preserve
              )
          },
          unrecognized_keys: :preserve
        )

    @impl true
    def run(params, _context), do: {:ok, params}
  end

  test "a tool definition does not require a defaulted field" do
    assert {:ok, [tool]} = Toolset.definitions([Lookup])
    json = ReqLLM.Schema.to_json(tool.parameter_schema)

    assert Enum.sort(json["required"]) == ["filter", "order_id"]
    assert json["properties"]["note"]["default"] == "none"
    assert json["properties"]["filter"]["required"] == ["status"]
    assert tool.strict
  end
end
