defmodule Jido.SchemaTest do
  use ExUnit.Case, async: true

  test "stored-state checks accept schemas constructed by Zoi" do
    schema =
      Zoi.object(
        %{
          count: Zoi.integer() |> Zoi.default(1),
          label: Zoi.string()
        },
        unrecognized_keys: :preserve
      )

    assert {:ok, %{count: 1, label: "one"}} = Jido.Schema.initialize(schema, %{label: "one"})
    assert :ok = Jido.Schema.validate(schema, %{count: 1, label: "one"})
    assert {:error, [%{code: :required}]} = Jido.Schema.validate(schema, %{label: "one"})
  end

  test "open map validation preserves undeclared fields without validating them" do
    schema = Zoi.object(%{count: Zoi.integer()}, unrecognized_keys: :preserve)
    input = %{count: 1, opaque: self()}

    assert {:ok, ^input} = Zoi.parse(schema, input)
  end

  test "initialization defaults absent fields and preserves explicit nullable values" do
    schema =
      Zoi.object(
        %{
          mode: Zoi.nullable(Zoi.string()) |> Zoi.default("standard"),
          required_mode: Zoi.string() |> Zoi.default("standard")
        },
        unrecognized_keys: :preserve
      )

    assert {:ok, %{mode: "standard", required_mode: "standard"}} = Jido.Schema.initialize(schema, %{})

    assert {:ok, %{mode: nil, required_mode: "standard"}} =
             Jido.Schema.initialize(schema, %{mode: nil})

    assert {:ok, %{mode: "standard", required_mode: "standard"}} =
             Jido.Schema.initialize(schema, %{required_mode: nil})

    assert {:error, [_]} = Jido.Schema.initialize(Zoi.string(), nil)
  end

  test "stored schemas reject key stripping" do
    schema = Zoi.object(%{count: Zoi.integer()}, unrecognized_keys: :strip)

    assert {:error, [error]} = Jido.Schema.validate(schema, %{count: 1, extra: true})
    assert Jido.Schema.error_code(error) == :joi_invalid_stored_schema
  end

  test "stored schemas reject transformations" do
    schema = Zoi.object(%{count: Zoi.integer() |> Zoi.transform(&(&1 + 1))}, unrecognized_keys: :preserve)

    assert {:error, [error]} = Jido.Schema.initialize(schema, %{count: 1})
    assert Jido.Schema.error_code(error) == :joi_invalid_stored_schema
  end

  test "stored validation reports refinements that change values" do
    schema = Zoi.object(%{count: Zoi.integer() |> Zoi.refine({__MODULE__, :mutate, []})}, unrecognized_keys: :preserve)

    assert {:error, [error]} = Jido.Schema.validate(schema, %{count: 1})
    assert Jido.Schema.changed_value?(error)
    assert Jido.Schema.error_code(error) == :joi_changed_value
    assert is_list(Jido.Schema.error_path(error))
    assert is_binary(Jido.Schema.error_message(error))
  end

  test "Zoi parse bang raises the upstream exception" do
    assert_raise Zoi.ParseError, fn -> Zoi.parse!(Zoi.integer(), "one") end
  end

  test "static validation rejects live values with exact paths" do
    assert Jido.Schema.validate_static(%{steps: [:one, self()]}) ==
             {:error, "runtime process values are not supported at [:steps, 1]"}

    assert Jido.Schema.validate_static([:one | :tail]) ==
             {:error, "improper list tails are not supported at [1]"}
  end

  test "static validation accepts named schema effects and rejects anonymous effects" do
    named = Zoi.any() |> Zoi.refine({__MODULE__, :accept, []})
    anonymous = Zoi.any() |> Zoi.refine(fn _value -> :ok end)

    assert :ok = Jido.Schema.validate_static(named)
    assert {:error, message} = Jido.Schema.validate_static(anonymous)
    assert message =~ "anonymous functions are not supported"
  end

  def accept(_value, _context), do: :ok

  def mutate(value, opts),
    do: %{opts[:ctx] | valid?: true, parsed: value + 1}

  describe "to_json_schema/1 required fields" do
    test "leaves out fields that validation fills from a default" do
      schema =
        Zoi.object(
          %{
            id: Zoi.string(),
            currency: Zoi.string() |> Zoi.default("usd"),
            flag: Zoi.boolean() |> Zoi.default(false),
            note: Zoi.string() |> Zoi.nullable() |> Zoi.default(nil),
            kept: Zoi.string() |> Zoi.default("x") |> Zoi.required()
          },
          unrecognized_keys: :preserve
        )

      json = Jido.Schema.JSON.to_json_schema(schema)

      assert json.required == [:id]
      assert json.properties.currency.default == "usd"

      assert {:ok, %{id: "a", currency: "usd", flag: false, note: nil, kept: "x"}} =
               Zoi.parse(schema, %{id: "a"})
    end

    test "keeps a field whose default sits inside a nullable branch, as validation requires it" do
      schema = Zoi.object(%{inner: Zoi.nullable(Zoi.default(Zoi.string(), "a"))}, unrecognized_keys: :preserve)

      assert Jido.Schema.JSON.to_json_schema(schema).required == [:inner]
      assert {:error, [%{code: :required}]} = Zoi.parse(schema, %{})
    end

    test "applies to nested objects and treats a field named default as data" do
      nested =
        Zoi.object(%{default: Zoi.string(), city: Zoi.string() |> Zoi.default("x")}, unrecognized_keys: :preserve)

      json =
        Jido.Schema.JSON.to_json_schema(
          Zoi.object(
            %{
              one: nested,
              many: Zoi.array(nested),
              maybe: Zoi.nullable(nested)
            },
            unrecognized_keys: :preserve
          )
        )

      assert json.required |> Enum.sort() == [:many, :maybe, :one]
      assert json.properties.one.required == [:default]
      assert json.properties.many.items.required == [:default]
      assert [%{type: :null}, %{required: [:default]}] = json.properties.maybe.anyOf
    end
  end

  test "an Action authoring contract does not require a defaulted field" do
    defmodule DefaultedFieldAction do
      use Jido.Action,
        name: "defaulted_field_action",
        schema:
          Zoi.object(
            %{
              order_id: Zoi.string(),
              note: Zoi.string() |> Zoi.default("n")
            },
            unrecognized_keys: :preserve
          )

      @impl true
      def run(params, _context), do: {:ok, params}
    end

    assert DefaultedFieldAction.authoring_contract()["input_schema"]["required"] == ["order_id"]
  end
end
