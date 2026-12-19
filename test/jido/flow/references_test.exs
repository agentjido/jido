defmodule Jido.Flow.ReferencesTest do
  use Covenant.Case, component: "jido.flow", async: true

  alias Jido.Flow
  alias Jido.Flow.Ref

  @tag obligation: ["jido.flow.I8", "jido.flow.I9"]
  test "every result use retains both paths and control dependencies stay separate" do
    result = Ref.result("load", [:items, 0, "id"])

    flow =
      Flow.new!(%{
        name: "order",
        components: [
          %{
            kind: :step,
            name: "charge",
            action: Unloaded,
            needs: ["audit", "load"],
            params: %{ids: [result, result], customer: Ref.input(:customer)}
          },
          %{kind: :step, name: "audit", action: Unloaded},
          %{kind: :step, name: "load", action: Unloaded}
        ],
        output: %{receipt: Ref.result("charge"), items: [result]}
      })

    assert {:ok, %{"charge" => %{needs: ["audit", "load"], references: ["load"]}}} = Flow.dependencies(flow)

    assert {:ok,
            [
              %{
                producer: "load",
                result_path: [:items, 0, "id"],
                consumer: "charge",
                field_path: [:call, :params, :ids, 0]
              },
              %{
                producer: "load",
                result_path: [:items, 0, "id"],
                consumer: "charge",
                field_path: [:call, :params, :ids, 1]
              },
              %{producer: "load", result_path: [:items, 0, "id"], consumer: :output, field_path: [:items, 0]},
              %{producer: "charge", result_path: [], consumer: :output, field_path: [:receipt]}
            ]} = Flow.references(flow)
  end

  defmodule Order do
    use Jido.Flow, name: "reference_sites"

    alias Jido.Test.Action.Fixtures.Actions.EchoParamsAction

    flow do
      step "load", action: EchoParamsAction, params: %{}

      selection "approval" do
        await "yes", event: "approved", match: %{id: result("load", :id)}
        await "no", event: "denied", match: %{id: result("load", :id)}
        timer "expired", after_ms: 500
      end

      choice "route" do
        option "charge", condition: result("approval", :selected) == "yes", action: EchoParamsAction, params: %{}
        option "cancel", condition: result("approval", :selected) == "no", action: EchoParamsAction, params: %{}
        otherwise action: EchoParamsAction, params: %{order: result("load")}
      end

      output result("route")
    end
  end

  @tag obligation: "jido.flow.I8"
  test "selection and choice index each match, condition operand and fallback" do
    assert {:ok, sites} = Flow.references(Order.flow())

    assert Enum.map(sites, &{&1.consumer, &1.field_path, &1.producer, &1.result_path}) == [
             {"approval", [:options, 0, :match, :id], "load", [:id]},
             {"approval", [:options, 1, :match, :id], "load", [:id]},
             {"route", [:fallback, :params, :order], "load", []},
             {"route", [:options, 0, :condition, :operands, 0], "approval", [:selected]},
             {"route", [:options, 1, :condition, :operands, 0], "approval", [:selected]},
             {:output, [], "route", []}
           ]
  end

  @tag obligation: "jido.flow.I8"
  test "an invalid graph returns the validation error without partial sites" do
    invalid = %{Order.flow() | output: Ref.result("absent")}
    assert {:error, %Jido.Error.ValidationError{message: message, details: details}} = Flow.validate(invalid)
    assert {:error, %Jido.Error.ValidationError{message: ^message, details: ^details}} = Flow.references(invalid)
  end
end
