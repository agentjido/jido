Code.require_file("../support/fuzz.exs", __DIR__)

if Version.match?(System.version(), "~> 1.20") do
  defmodule Jido.Joi.Property.AdapterParityTest do
    use Covenant.Case, component: "jido.joi.adapter", async: true
    use ExUnitProperties
    alias Jido.Joi
    alias Jido.Test.Property.Fuzz
    @moduletag :offline_proof
    @moduletag obligation: "jido.joi.adapter.I1"

    defmodule Form do
      use GuardedStruct

      guardedstruct enforce: true do
        field(:label, :string, derives: "sanitize(trim) validate(string, min_len=2)")
        field(:count, :integer, derives: "validate(integer)")
        field(:active, :boolean, default: false, derives: "validate(boolean)")
      end
    end

    @schema Joi.from!(Joi.GuardedStruct, Form)
    @native Zoi.object(%{
              label: Zoi.string() |> Zoi.min(2),
              count: Zoi.integer(),
              active: Zoi.default(Zoi.boolean(), false)
            })

    @tag :property
    @tag fuzz_id: "guarded_parity", timeout: 60_000
    test "generated values preserve omission, explicit false and the exact output type", context do
      check_parity(context)
    end

    @tag :fuzz
    @tag fuzz_id: "guarded_parity"
    @tag max_runs: 1_000, max_run_time: 60_000, timeout: 120_000
    test "fuzz: GuardedStruct matches independent Zoi and builder results", context do
      check_parity(context)
    end

    defp check_parity(context) do
      generator =
        fixed_map(%{
          "label" => one_of([string(:alphanumeric, max_length: 24), member_of(["東京", "é", "🧑‍💻", "  "])]),
          "count" => integer(-100_000..100_000),
          "active" => boolean(),
          "default" => boolean()
        })

      Fuzz.check("guarded_parity", generator, Map.to_list(context), fn sample ->
        label = String.trim(sample["label"])
        input = %{label: " " <> label <> " ", count: sample["count"]}
        input = if sample["default"], do: input, else: Map.put(input, :active, sample["active"])
        expected = %{label: label, count: sample["count"], active: Map.get(input, :active, false)}
        wire = input |> JSON.encode!() |> JSON.decode!()
        native = Zoi.parse(@native, %{input | label: label})

        if String.length(label) >= 2 do
          assert native === {:ok, expected}
          assert {:ok, form} = Form.builder(input)
          assert Map.from_struct(form) === expected
          assert Joi.parse(@schema, input) === native
          assert Joi.parse(@schema, expected) === native
          assert Joi.parse(@schema, wire, coerce: true) === native
        else
          assert {:error, [%{path: [:label]}]} = native
          assert {:error, [%{field: :label, action: :min_len}]} = Form.builder(input)
          assert {:error, [%{path: [:label], code: :min_len}]} = Joi.parse(@schema, input)
          assert {:error, [%{path: [:label], code: :min_len}]} = Joi.parse(@schema, wire, coerce: true)
        end

        for key <- [:count, :active] do
          invalid = Map.put(%{expected | label: "valid"}, key, "bad")
          assert {:error, [%{path: [^key]}]} = Joi.parse(@schema, invalid)
          assert {:error, [%{path: [^key]}]} = Zoi.parse(@native, invalid)
        end

        ["wire", "invalid_type", "builder"]
      end)
    end
  end
end
