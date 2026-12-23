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

  defmodule Shelf do
    alias Jido.Joi

    use Jido.Codec,
      schema:
        Joi.object(%{
          counts: Joi.map(Joi.enum([:cold, :warm]), Joi.array(Joi.integer())),
          kind: Joi.literal(:box),
          label: Joi.string(),
          home: Address.schema()
        })

    codec(:label, decode: {String, :upcase}, encode: {String, :replace, ["-", "_"]})
  end

  test "decodes and dumps enum keys, literals, nested codecs, and MFA callbacks" do
    wire = %{
      "counts" => %{"cold" => [1, 2], "warm" => []},
      "kind" => "box",
      "label" => "a-b",
      "home" => %{"street" => "Main", "postalCode" => "60601"}
    }

    assert {:ok, shelf} = Shelf.from_map(wire)

    assert shelf == %{
             counts: %{cold: [1, 2], warm: []},
             kind: :box,
             label: "A-B",
             home: %Address{street: "Main", postal_code: "60601"}
           }

    assert Shelf.dump(shelf) == %{wire | "label" => "A_B"}

    nested_error = put_in(wire, ["home", "postalCode"], 60_601)
    assert {:error, [%{path: ["home" | _field]}]} = Shelf.from_map(nested_error)

    array_error = put_in(wire, ["counts", "cold"], [1, "two"])
    assert {:error, [%{path: [:counts, :cold, 1]}]} = Shelf.from_map(array_error)
  end

  test "passes literal MFA arguments as values and rejects arguments that are not literals" do
    object = "Jido.Joi.object(%{label: Jido.Joi.string()})"

    [{probe, _bytecode}] =
      Code.compile_string("""
      defmodule Jido.Codec.CompilerTest.LiteralArgs do
        use Jido.Codec, schema: #{object}

        codec(:label, decode: {__MODULE__, :tag, [%{k: 1}, {:a, :b, :c}]})

        def tag(value, %{k: k}, {:a, :b, last}), do: "\#{value}:\#{k}:\#{last}"
      end
      """)

    assert probe.from_map(%{"label" => "x"}) == {:ok, %{label: "x:1:c"}}

    modules =
      Code.compile_string("""
      defmodule Jido.Codec.CompilerTest.AliasedArgs.Target do
        defstruct [:v]
      end

      defmodule Jido.Codec.CompilerTest.AliasedArgs do
        alias Jido.Codec.CompilerTest.AliasedArgs.Target
        use Jido.Codec, schema: #{object}

        codec(:label, decode: {__MODULE__, :tag, [Target, %Target{v: 2}]})

        def tag(value, module, %{__struct__: module, v: v}), do: "\#{value}:\#{inspect(module)}:\#{v}"
      end
      """)

    {aliased, _bytecode} = Enum.find(modules, fn {module, _bytecode} -> function_exported?(module, :from_map, 1) end)

    assert aliased.from_map(%{"label" => "x"}) ==
             {:ok, %{label: "x:Jido.Codec.CompilerTest.AliasedArgs.Target:2"}}

    for {args, index} <- Enum.with_index([~S|[%{k: Map.new()}]|, ~S|[String.upcase("a")]|, "[@extra]"]) do
      source = """
      defmodule Jido.Codec.CompilerTest.NonLiteralArgs#{index} do
        use Jido.Codec, schema: #{object}
        @extra "-"
        codec(:label, encode: {String, :replace, #{args}})
      end
      """

      error = assert_raise CompileError, fn -> Code.compile_string(source) end
      assert Exception.message(error) =~ "codec :label :encode must be a function name or MFA"
    end
  end

  test "rejects invalid codec declarations at compile time" do
    object = "Jido.Joi.object(%{name: Jido.Joi.string(), label: Jido.Joi.string()})"

    cases = [
      {{":bad", ""}, "codec options must be a keyword list"},
      {{"schema: #{object}, strict: true", ""}, "unknown codec options: [:strict]"},
      {{"schema: #{object}", "codec(123)"}, "codec field must be an atom or string"},
      {{"schema: #{object}", "codec(:name, :bad)"}, "codec options must be a keyword list"},
      {{"schema: #{object}", "codec(:name, rename: \"n\")"}, "unknown codec options: [:rename]"},
      {{"schema: #{object}", "codec(:name, as: \"\")"}, "codec :name :as must be a nonempty string"},
      {{"schema: #{object}", "codec(:name, decode: \"trim\")"}, "codec :name :decode must be a function name or MFA"},
      {{"schema: #{object}", "codec(:name, omit: true)"}, "codec :name :omit must be false or :nil"},
      {{"schema: 5", ""}, "schema must be a Joi schema, got: 5"},
      {{"schema: Jido.Joi.string()", ""}, "codec schema must describe a struct or map"},
      {{"schema: #{object}", "codec(:missing)"}, "codec options name unknown fields: [:missing]"},
      {{"schema: #{object}", "codec(:name, as: \"label\")"}, "codec fields must have unique JSON names"},
      {{"schema: #{object}", "codec(:name)\ncodec(:name)"}, "each codec field can be declared only once"},
      {{"schema: Jido.Joi.map(Jido.Joi.string(), Jido.Joi.integer())", "codec(:name)"},
       "codec field options require a field-based schema"},
      {{"schema: Jido.Test.Codec.Fixtures.Address.schema()", ""},
       "struct codec schema belongs to Jido.Test.Codec.Fixtures.Address"},
      {{"schema: Jido.Joi.object(%{name: Jido.Joi.lazy(fn -> Jido.Joi.string() end)})", ""},
       "codec schema is not static: lazy schemas are not supported"}
    ]

    for {{{use_opts, body}, message}, index} <- Enum.with_index(cases) do
      source = """
      defmodule Jido.Codec.CompilerTest.Invalid#{index} do
        use Jido.Codec, #{use_opts}
        #{body}
      end
      """

      error = assert_raise CompileError, fn -> Code.compile_string(source) end
      assert Exception.message(error) =~ message
    end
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
