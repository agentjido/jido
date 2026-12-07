defmodule Jido.Codec.CompilerTest do
  use Covenant.Case, component: "jido.codec.compiler", async: true

  @moduletag obligation: "jido.codec.compiler.I2"

  alias Jido.Codec.Document
  alias Jido.Test.Codec.Fixtures.{Address, NamedMap, Person}

  test "compiles nested struct decoding from one Joi schema" do
    input = %{
      "name" => " Ada ",
      "address" => %{"street" => "Main", "postalCode" => "60601"},
      "state" => "active",
      "nickname" => nil,
      "tag" => "math"
    }

    assert {:ok,
            %Person{
              name: "Ada",
              address: %Address{street: "Main", postal_code: "60601"},
              state: :active,
              nickname: nil,
              tag: "math"
            }} = Person.from_map(input)
  end

  test "decodes with Elixir JSON" do
    json =
      ~s({"name":"Ada","address":{"street":"Main","postalCode":"60601"},"state":"disabled","tag":"math"})

    assert {:ok, %Person{state: :disabled, nickname: nil}} = Person.decode(json)
    assert %Person{state: :disabled} = Person.decode!(json)
  end

  test "dumps aliases and atom enums without keeping omitted nil fields" do
    person = %Person{
      name: "Ada",
      address: %Address{street: "Main", postal_code: "60601"},
      state: :active,
      nickname: nil,
      tag: "math"
    }

    assert Person.dump(person) == %{
             "name" => "ada",
             "address" => %{"street" => "Main", "postalCode" => "60601"},
             "state" => "active",
             "tag" => "math"
           }

    assert JSON.decode!(JSON.encode!(person)) == Person.dump(person)
  end

  test "compiles named map codecs" do
    assert {:ok, %{state: :ready, count: 2}} =
             NamedMap.from_map(%{"state" => "ready", "count" => 2})

    assert NamedMap.dump(%{state: :stopped, count: 3}) == %{
             "state" => "stopped",
             "count" => 3
           }
  end

  test "uses the Joi unknown-field and validation errors" do
    assert {:error, [%Zoi.Error{code: :unrecognized_key, path: ["extra"]}]} =
             NamedMap.from_map(%{"state" => "ready", "count" => 2, "extra" => true})

    assert {:error, [%Zoi.Error{} | _rest]} =
             NamedMap.from_map(%{"state" => "unknown", "count" => 2})
  end

  defmodule OpenNames do
    alias Jido.Joi

    use Jido.Codec,
      schema:
        Joi.object(%{
          name: Joi.string(),
          typed: Joi.map(Joi.union([Joi.atom(), Joi.string()]), Joi.integer())
        })

    codec(:name, as: "label")
  end

  test "refuses to dump two entries with the same JSON key" do
    assert_raise ArgumentError, ~r/duplicate JSON key "label"/, fn ->
      OpenNames.dump(%{:name => "declared", "label" => "extra"})
    end

    assert_raise ArgumentError, ~r/duplicate JSON key "name"/, fn ->
      OpenNames.dump(%{typed: %{:name => 1, "name" => 2}})
    end

    assert OpenNames.dump(%{name: "declared", typed: %{name: 1}}) ==
             %{"label" => "declared", "typed" => %{"name" => 1}}
  end

  test "compiles the JSON Schema from Joi" do
    assert get_in(Person.json_schema(), [:properties, :state, :enum]) == [:active, :disabled]
  end

  test "the JSON Schema describes the wire shape" do
    schema = Person.json_schema()
    address = schema.properties.address

    assert %{"postalCode" => %{type: :string}} = address.properties
    refute Map.has_key?(address.properties, :postal_code)
    assert "postalCode" in address.required
    refute :postal_code in address.required

    assert Map.has_key?(schema.properties, :nickname)
    refute :nickname in schema.required

    for name <- [:name, :address, :state, :tag], do: assert(name in schema.required)
  end

  defmodule WireNames do
    alias Jido.Joi

    @schema Joi.object(%{
              first_name: Joi.string(),
              leaves: Joi.array(Address.schema()),
              maybe: Joi.nullable(Address.schema()),
              rows: Joi.array(Joi.object(%{cell: Joi.string()})),
              region: Joi.string() |> Joi.default("us")
            })
    use Jido.Codec, schema: @schema
    codec(:first_name, as: "firstName")
  end

  test "the JSON Schema applies wire names inside arrays and unions" do
    schema = WireNames.json_schema()

    assert %{required: required, properties: %{"firstName" => %{type: :string}} = properties} =
             schema

    assert "firstName" in required
    assert Map.has_key?(properties, :region)
    refute :region in required
    assert %{"postalCode" => _} = properties.leaves.items.properties
    assert [%{type: :null}, %{properties: %{"postalCode" => _}}] = properties.maybe.anyOf
    assert %{cell: _} = properties.rows.items.properties
  end

  test "enforces Document bounds and duplicate-key rejection in compiled decoders" do
    duplicate_json = ~s({"state":"ready","state":"stopped","count":2})

    assert {:error,
            %Document.Error{
              reason: :duplicate_key,
              path: ["state"],
              details: %{key: "state"}
            }} = NamedMap.decode(duplicate_json)

    assert_raise Document.Error, fn -> NamedMap.decode!(duplicate_json) end

    improper = %{"state" => ["ready" | :tail], "count" => 2}
    assert {:error, %Document.Error{reason: :list}} = NamedMap.from_map(improper)
    assert_raise Document.Error, fn -> NamedMap.from_map!(improper) end

    deep = Enum.reduce(1..102, "leaf", fn _index, acc -> %{"nested" => acc} end)
    assert {:error, %Document.Error{reason: :depth}} = NamedMap.from_map(deep)

    name = String.duplicate("a", 128)

    padded_json =
      JSON.encode!(%{
        "name" => name,
        "address" => %{"street" => "Main", "postalCode" => "60601"},
        "state" => "active",
        "tag" => String.duplicate("x", 1_000_000)
      })

    assert {:ok, %Person{name: decoded_name}} = Person.decode(padded_json)
    assert decoded_name == name
    assert :binary.referenced_byte_size(decoded_name) == byte_size(decoded_name)
  end
end
