defmodule Jido.Joi.AdapterCase do
  @moduledoc """
  Shared ExUnit checks for adapters that project a closed scalar object.
  Pass a schema with required `:name`, `:count` and `:active` fields.
  Native Joi provides the reference schema. The examples specify the expected values.
  """
  import ExUnit.Assertions
  alias Jido.Joi

  def check_scalars!(schema) do
    native = Joi.object(%{name: Joi.string(), count: Joi.integer(), active: Joi.boolean()}, unrecognized_keys: :error)
    assert :ok == Joi.validate_static(schema)
    assert Joi.to_json_schema(schema) === Joi.to_json_schema(native)

    for name <- ["Ada", "  ", "東京", "é", "🧑‍💻"], count <- [-9, 0, 42], active <- [false, true] do
      expected = %{name: name, count: count, active: active}
      json = JSON.decode!(JSON.encode!(expected))
      strings = %{json | "count" => Integer.to_string(count), "active" => to_string(active)}

      for {input, coerce} <- [{expected, false}, {json, true}, {strings, true}] do
        assert Joi.parse(native, input, coerce: coerce) === {:ok, expected}
        assert Joi.parse(schema, input, coerce: coerce) === {:ok, expected}
        assert Joi.parse(schema, expected) === {:ok, expected}
      end
    end

    valid = %{name: "Ada", count: 0, active: false}

    for {key, wrong} <- [name: 42, count: "42", active: "false"],
        input <- [Map.delete(valid, key), Map.put(valid, key, wrong), Map.put(valid, key, nil)] do
      assert {:error, [%{path: [^key], code: code}]} = Joi.parse(native, input)
      assert {:error, [%{path: [^key], code: ^code}]} = Joi.parse(schema, input)
    end

    assert {:error, _} = Joi.parse(schema, Map.put(valid, :extra, true))
  end
end
