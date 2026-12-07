defmodule Jido.Signal.CatalogTest do
  use Jido.Test.Signal.Case, async: true
  use Covenant.Case, component: "jido.signal.routing", async: true

  @moduletag obligation: "jido.signal.routing.I1"

  alias Jido.Signal
  alias Jido.Signal.Catalog
  alias Jido.Error.ValidationError

  defmodule MessageReceived do
    use Jido.Signal,
      type: "example.message.received",
      default_source: "/messages",
      dataschema: "https://example.com/message/v1",
      schema: Jido.Joi.object(%{"text" => Jido.Joi.string(), "room" => Jido.Joi.string()}, unrecognized_keys: :error)
  end

  defmodule MessageReceivedV2 do
    use Jido.Signal,
      type: "example.message.received",
      default_source: "/messages",
      dataschema: "https://example.com/message/v2",
      schema: Jido.Joi.object(%{"body" => Jido.Joi.string()}, unrecognized_keys: :error)
  end

  defmodule ConflictingMessage do
    use Jido.Signal,
      type: "example.message.received",
      dataschema: "https://example.com/message/v1"
  end

  defmodule TemperatureMeasured do
    use Jido.Signal,
      type: "example.sensor.temperature",
      default_source: "/sensors",
      schema:
        Jido.Joi.object(%{
          "celsius" => Jido.Joi.number(),
          "unit" => Jido.Joi.string() |> Jido.Joi.default("C")
        })
  end

  defmodule TemperatureMeasuredV2 do
    use Jido.Signal,
      type: "example.sensor.temperature",
      default_source: "/sensors",
      dataschema: "urn:example:temperature:v2",
      schema: Jido.Joi.object(%{"kelvin" => Jido.Joi.number()}, unrecognized_keys: :error)
  end

  defmodule StrictAtomKeys do
    use Jido.Signal,
      type: "example.atom.strict",
      default_source: "/test",
      schema: Jido.Joi.object(%{value: Jido.Joi.integer()})
  end

  defmodule CoercedKeys do
    use Jido.Signal,
      type: "example.keys.coerced",
      default_source: "/test",
      schema: Jido.Joi.object(%{"nested" => Jido.Joi.object(%{value: Jido.Joi.integer()}, coerce: true)}, coerce: true)
  end

  defmodule BinaryData do
    use Jido.Signal,
      type: "example.binary",
      default_source: "/test",
      schema: Jido.Joi.string()
  end

  defmodule DefaultedData do
    use Jido.Signal,
      type: "example.defaulted",
      schema: Jido.Joi.string() |> Jido.Joi.default("fallback")
  end

  defmodule NullableData do
    use Jido.Signal,
      type: "example.nullable",
      schema: Jido.Joi.string() |> Jido.Joi.nullable()
  end

  defmodule NumberData do
    use Jido.Signal,
      type: "example.number",
      schema: Jido.Joi.number() |> Jido.Joi.transform({Jido.Signal.CatalogTest, :float_value, []})
  end

  defmodule NormalizedData do
    use Jido.Signal,
      type: "example.normalized",
      schema:
        Jido.Joi.union([Jido.Joi.string(), Jido.Joi.object(%{"text" => Jido.Joi.string()})])
        |> Jido.Joi.transform({Jido.Signal.CatalogTest, :normalize_text, []})
  end

  defmodule ChangesData do
    use Jido.Signal,
      type: "example.changed",
      schema: Jido.Joi.any() |> Jido.Joi.transform({Jido.Signal.CatalogTest, :change_data, []})
  end

  defmodule IncompleteDefinition do
    def __signal_definition__, do: %{}
    def type, do: "incomplete.definition"
  end

  defmodule InvalidMetadata do
    def __signal_definition__, do: %{type: "", dataschema: "/relative", schema: :invalid}
    def type, do: ""
    def dataschema, do: "/relative"
    def schema, do: :invalid
  end

  defmodule FragmentMetadata do
    def __signal_definition__, do: %{type: type(), dataschema: "https://example.com/schema#v1", schema: Jido.Joi.any()}
    def type, do: "legacy.fragment"
  end

  @tag obligation: "jido.signal.routing.I1"
  test "requires absolute dataschema URIs without fragments when registering definitions" do
    assert_error(Catalog.new([FragmentMetadata]), :invalid_definitions)
  end

  defmodule NonMapMetadata do
    def __signal_definition__, do: :invalid
    def type, do: "invalid.metadata"
    def dataschema, do: nil
    def schema, do: Jido.Joi.any()
  end

  defmodule RaisingMetadata do
    def __signal_definition__, do: raise(ArgumentError, "invalid definition metadata")
    def type, do: "raising.metadata"
    def dataschema, do: nil
    def schema, do: Jido.Joi.any()
  end

  defmodule ThrowingMetadata do
    def __signal_definition__, do: throw(:invalid_definition)
    def type, do: "throwing.metadata"
  end

  defmodule ExitingMetadata do
    def __signal_definition__, do: exit(:invalid_definition)
    def type, do: "exiting.metadata"
  end

  defmodule FaultyValidator do
    use Jido.Signal,
      type: "example.faulty",
      default_source: "/test",
      schema: Jido.Joi.any() |> Jido.Joi.refine({Jido.Signal.CatalogTest, :faulty_validator, []})
  end

  setup do
    catalog = Catalog.new!([MessageReceived, MessageReceivedV2, TemperatureMeasured])
    %{catalog: catalog}
  end

  describe "new/1" do
    test "rejects invalid definition metadata before it builds the index" do
      for module <- [
            InvalidMetadata,
            NonMapMetadata,
            RaisingMetadata,
            ThrowingMetadata,
            ExitingMetadata
          ] do
        error = assert_error(Catalog.new([module]), :invalid_definitions)
        assert error.details.definition == module
        assert error.details.reason != nil
      end
    end

    test "retains a metadata snapshot when a registered module is replaced" do
      module = unique_module("CatalogSnapshot")

      on_exit(fn ->
        :code.delete(module)
        :code.purge(module)
      end)

      create_module(
        module,
        quote do
          use Jido.Signal,
            type: "snapshot.event",
            default_source: "/test",
            dataschema: "urn:example:snapshot:v1",
            schema: Jido.Joi.string()
        end
      )

      first = Catalog.new!([module])
      original = module.new!("original", id: "original-id")
      :code.delete(module)
      :code.purge(module)

      create_module(
        module,
        quote do
          use Jido.Signal,
            type: "snapshot.event",
            default_source: "/test",
            dataschema: "urn:example:snapshot:v2",
            schema: Jido.Joi.integer()
        end
      )

      second = Catalog.new!([module])
      replacement = module.new!(2)
      assert {:ok, ^original} = Catalog.validate(first, original)
      assert {:ok, ^replacement} = Catalog.validate(second, replacement)
      assert_error(Catalog.validate(first, replacement), :unknown_dataschema)
      assert_error(Catalog.validate(second, original), :unknown_dataschema)
      assert_error(Catalog.validate(first, %{original | data: 2}), :invalid_data)
    end

    test "builds an empty catalog and rejects unknown types" do
      assert {:ok, catalog} = Catalog.new([])
      assert_error(Catalog.validate(catalog, message()), :unknown_type)
    end

    test "rejects invalid collections and explicit definitions" do
      for value <- [
            nil,
            %{},
            "module",
            [MessageReceived | :tail],
            [String],
            [IncompleteDefinition],
            ["example.message.received"],
            [:unloaded_module]
          ] do
        error = assert_error(Catalog.new(value), :invalid_definitions)
        assert is_list(error.details.reason)
      end
    end

    test "rejects all duplicate pairs, including a repeated module" do
      for {first, other} <- [
            {MessageReceived, MessageReceived},
            {MessageReceived, ConflictingMessage},
            {TemperatureMeasured, TemperatureMeasured}
          ] do
        error = assert_error(Catalog.new([first, other]), :duplicate_definition)
        assert error.details.type == first.type()
        assert error.details.dataschema == first.dataschema()
        assert error.details.definitions == [first, other]
      end

      assert_raise ValidationError, fn -> Catalog.new!([MessageReceived, MessageReceived]) end
    end
  end

  describe "validate/2" do
    test "rejects malformed catalog values without raising", %{catalog: catalog} do
      for definitions <- [
            nil,
            [],
            %{MessageReceived.type() => nil},
            %{MessageReceived.type() => %{MessageReceived.dataschema() => :invalid}},
            %{
              MessageReceived.type() => %{
                MessageReceived.dataschema() => {MessageReceived, :invalid}
              }
            },
            %{MessageReceived.type() => %{MessageReceived.dataschema() => {"module", Jido.Joi.any()}}}
          ] do
        invalid = %{catalog | definitions: definitions}
        error = assert_error(Catalog.validate(invalid, message()), :invalid_input)
        assert error.subject == :catalog
        assert_error(Catalog.decode(invalid, Jido.Signal.Codec.to_map(message())), :invalid_input)
      end
    end

    test "keeps identity and context during domain revalidation", %{catalog: catalog} do
      signal = message()
      assert {:ok, ^signal} = Catalog.validate(catalog, signal)
      assert {:ok, ^signal} = Catalog.validate(catalog, signal)
    end

    test "checks an unrelated family and applies its data defaults", %{catalog: catalog} do
      signal = Signal.new!(TemperatureMeasured.type(), %{"celsius" => 21.5}, source: "/remote")
      assert {:ok, validated} = Catalog.validate(catalog, signal)
      assert validated == %{signal | data: %{"celsius" => 21.5, "unit" => "C"}}
    end

    test "selects each schema version exactly", %{catalog: catalog} do
      signal = MessageReceivedV2.new!(%{"body" => "hello"})
      assert {:ok, ^signal} = Catalog.validate(catalog, signal)

      assert_error(
        Catalog.validate(catalog, %{message() | dataschema: signal.dataschema}),
        :invalid_data
      )
    end

    test "reports unknown types and schema identities", %{catalog: catalog} do
      signal = message()

      error =
        assert_error(Catalog.validate(catalog, %{signal | type: "unknown.type"}), :unknown_type)

      assert error.details.type == "unknown.type"

      for schema <- [nil, "https://example.com/message/v3"] do
        error =
          assert_error(
            Catalog.validate(catalog, %{signal | dataschema: schema}),
            :unknown_dataschema
          )

        assert error.details.dataschema == schema
      end

      sensor = TemperatureMeasured.new!(%{"celsius" => 1})

      assert_error(
        Catalog.validate(catalog, %{sensor | dataschema: MessageReceived.dataschema()}),
        :unknown_dataschema
      )
    end

    test "compares URI text exactly and permits a URN schema identity", %{catalog: catalog} do
      for schema <- [
            "https://EXAMPLE.com/message/v1",
            "https://example.com/message/v1/",
            "https://example.com/message/v1#schema",
            "https://example.com/message/%76%31",
            "http://example.com/message/v1"
          ] do
        assert_error(
          Catalog.validate(catalog, %{message() | dataschema: schema}),
          :unknown_dataschema
        )
      end

      catalog = Catalog.new!([TemperatureMeasured, TemperatureMeasuredV2])

      for module <- [TemperatureMeasured, TemperatureMeasuredV2] do
        data =
          if module == TemperatureMeasured, do: %{"celsius" => 1}, else: %{"kelvin" => 274.15}

        signal = module.new!(data)
        assert {:ok, ^signal} = Catalog.validate(catalog, signal)
      end

      signal = TemperatureMeasuredV2.new!(%{"kelvin" => 274.15})
      assert_error(Catalog.validate(catalog, %{signal | dataschema: nil}), :invalid_data)
    end

    test "does not treat a type path as a wildcard" do
      catalog = Catalog.new!([TemperatureMeasured])
      signal = Signal.new!("example.sensor.*", %{"celsius" => 1}, source: "/test")
      assert_error(Catalog.validate(catalog, signal), :unknown_type)
    end

    test "retains domain errors and the chosen definition", %{catalog: catalog} do
      error =
        assert_error(
          Catalog.validate(catalog, %{message() | data: %{"text" => 10}}),
          :invalid_data
        )

      assert error.details.definition == MessageReceived
      assert [%{} | _] = error.details.reason
    end

    test "rejects invalid core attributes before lookup", %{catalog: catalog} do
      for {key, value} <- [
            id: nil,
            source: "bad source",
            time: "bad",
            specversion: "2.0",
            dataschema: "/relative",
            data_present?: :invalid,
            data_base64?: :invalid
          ] do
        assert_error(Catalog.validate(catalog, Map.put(message(), key, value)), :invalid_envelope)
      end
    end

    test "validates and normalizes transport context", %{catalog: catalog} do
      signal = %{message() | extensions: %{traceparent: "valid opaque text", attempt: 2}}
      assert {:ok, validated} = Catalog.validate(catalog, signal)
      assert validated.extensions == %{"traceparent" => "valid opaque text", "attempt" => 2}

      for context <- [
            nil,
            %{"invalid" => %{}},
            %{"badName" => "x"},
            %{"attempt" => nil},
            %{"attempt" => 2_147_483_648},
            %{"traceparent" => "b", traceparent: "a"}
          ] do
        assert_error(
          Catalog.validate(catalog, %{signal | extensions: context}),
          :invalid_envelope
        )
      end
    end

    test "rejects values that are not Signals", %{catalog: catalog} do
      for value <- [nil, [], Jido.Signal.Codec.to_map(message()), %{type: "unknown"}] do
        assert_error(Catalog.validate(catalog, value), :invalid_input)
      end

      assert_error(Catalog.validate(nil, message()), :invalid_input)
    end

    test "constructor options cannot change definition identity or validated data", %{
      catalog: catalog
    } do
      signal =
        MessageReceived.new!(%{"text" => "hello", "room" => "one"},
          type: TemperatureMeasured.type(),
          data: %{"celsius" => 1},
          dataschema: MessageReceivedV2.dataschema()
        )

      assert signal.type == MessageReceived.type()
      assert signal.dataschema == MessageReceived.dataschema()
      assert {:ok, ^signal} = Catalog.validate(catalog, signal)

      sensor =
        TemperatureMeasured.new!(%{"celsius" => 1}, dataschema: MessageReceived.dataschema())

      assert sensor.dataschema == nil
      assert {:ok, ^sensor} = Catalog.validate(catalog, sensor)
    end

    test "contains schema callback faults in structured errors" do
      catalog = Catalog.new!([FaultyValidator])

      for data <- [:raise, :throw, :exit] do
        signal = Signal.new!(FaultyValidator.type(), data, source: "/test")
        error = assert_error(Catalog.validate(catalog, signal), :validation_failed)
        assert error.details.definition == FaultyValidator
        assert error.details.reason != nil
      end
    end
  end

  test "catalog failures can use the package public error adapter", %{catalog: catalog} do
    malformed_time = %{DateTime.utc_now() | year: nil}

    results = [
      Catalog.new([InvalidMetadata]),
      Catalog.new([RaisingMetadata]),
      Catalog.validate(catalog, %{message() | dataschema: "urn:unknown"}),
      Catalog.validate(catalog, %{message() | data: false}),
      Catalog.decode(catalog, message() |> Jido.Signal.Codec.to_map() |> Map.put("time", malformed_time))
    ]

    for result <- results do
      assert {:error, error} = result
      public = Jido.Error.to_map(error)
      assert public.type == :validation_error
      refute public.retryable?
      assert public.details.code == error.details.code
      assert {:ok, _json} = Jason.encode(public)
    end
  end

  describe "decode/3" do
    test "wraps duplicate JSON envelope keys as a decode failure" do
      catalog = Catalog.new!([MessageReceived])
      json = ~S({"specversion":"1.0","id":"first","id":"second","source":"/test","type":"ignored"})
      error = assert_error(Catalog.decode(catalog, json), :decode_failed)
      assert {:json_decode_failed, _message} = error.details.reason
    end

    test "keeps normalized data and its wire representation consistent" do
      catalog = Catalog.new!([DefaultedData, NormalizedData, NumberData])

      base = %{
        "specversion" => "1.0",
        "id" => "original",
        "source" => "/wire",
        "time" => "2026-10-12T01:02:03Z",
        "subject" => "original"
      }

      cases = [
        {Map.put(base, "type", DefaultedData.type()), "fallback"},
        {base
         |> Map.put("type", NormalizedData.type())
         |> Map.put("data_base64", Base.encode64("hello")), %{"text" => "hello"}},
        {base |> Map.put("type", NumberData.type()) |> Map.put("data", 1), 1.0}
      ]

      for {wire, expected_data} <- cases do
        expected = wire |> Map.delete("data_base64") |> Map.put("data", expected_data)
        assert {:ok, signal} = Catalog.decode(catalog, Jason.encode!(wire))
        assert signal.data === expected_data
        assert signal.data_present?
        refute signal.data_base64?
        assert Jido.Signal.Codec.to_map(signal) == expected
        assert {:ok, json} = Jido.Signal.Codec.serialize(signal)
        assert Jason.decode!(json) == expected
        assert {:ok, ^signal} = Jido.Signal.Codec.deserialize(json)
        assert {:ok, ^signal} = Catalog.validate(catalog, signal)
      end
    end

    test "retains data presence and the binary representation when a schema changes data" do
      catalog = Catalog.new!([ChangesData])
      original = Signal.new!(type: ChangesData.type(), source: "/test", subject: "record", tenantid: "one")
      wire = Signal.Codec.to_map(original)

      for {member, input, data, base64?} <- [
            {"data", "null", nil, false},
            {"data", "binary", <<255>>, true},
            {"data_base64", Base.encode64("text"), "TEXT", true}
          ] do
        assert {:ok, signal} = Catalog.decode(catalog, Map.put(wire, member, input))
        assert signal == %{original | data: data, data_present?: true, data_base64?: base64?}

        expected =
          if base64?,
            do: Map.put(wire, "data_base64", Base.encode64(data)),
            else: Map.put(wire, "data", data)

        assert Signal.Codec.to_map(signal) == expected
      end
    end

    test "preserves the difference between absent data and explicit null data" do
      catalog = Catalog.new!([NullableData])

      base = %{
        "specversion" => "1.0",
        "id" => "nullable",
        "source" => "/test",
        "type" => NullableData.type()
      }

      for {wire, present?} <- [{base, false}, {Map.put(base, "data", nil), true}] do
        assert {:ok, signal} = Catalog.decode(catalog, Jason.encode!(wire))
        assert signal.data == nil
        assert signal.data_present? == present?
        assert Jido.Signal.Codec.to_map(signal) == wire
        assert {:ok, ^signal} = Catalog.validate(catalog, signal)
      end
    end

    test "treats an absent and a null schema as the same nil identity", %{catalog: catalog} do
      signal = TemperatureMeasured.new!(%{"celsius" => 10})
      wire = Jido.Signal.Codec.to_map(signal)

      for map <- [wire, Map.put(wire, "dataschema", nil)] do
        assert {:ok, ^signal} = Catalog.decode(catalog, map)
        assert {:ok, ^signal} = Catalog.decode(catalog, Jason.encode!(map))
      end
    end

    test "contains codec faults from invalid map values", %{catalog: catalog} do
      malformed_time = %{DateTime.utc_now() | year: nil}
      wire = message() |> Jido.Signal.Codec.to_map() |> Map.put("time", malformed_time)
      assert_error(Catalog.decode(catalog, wire), :decode_failed)
    end

    test "round trips JSON and preserves all supplied metadata", %{catalog: catalog} do
      signal = message()
      assert {:ok, json} = Jido.Signal.Codec.serialize(signal)
      assert {:ok, ^signal} = Catalog.decode(catalog, json)
      assert {:ok, ^signal} = Catalog.decode(catalog, Jido.Signal.Codec.to_map(signal))
      assert {:ok, decoded} = Catalog.decode(catalog, json)
      assert {:ok, ^json} = Jido.Signal.Codec.serialize(decoded)
    end

    test "revalidates JSON data after generic envelope decode", %{catalog: catalog} do
      wire = message() |> Jido.Signal.Codec.to_map() |> Map.put("data", %{"text" => false, "room" => "one"})
      assert {:ok, _signal} = Jido.Signal.Codec.from_map(wire)
      assert_error(Catalog.decode(catalog, Jason.encode!(wire)), :invalid_data)
    end

    test "does not create atoms from runtime types, schema identities, or keys", %{
      catalog: catalog
    } do
      suffix = Integer.to_string(System.unique_integer([:positive]))
      names = ["runtime.type." <> suffix, "urn:runtime:schema:" <> suffix, "key" <> suffix]
      [type, schema, key] = names

      for name <- names do
        assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
      end

      wire = message() |> Jido.Signal.Codec.to_map() |> Map.put(key, true)
      assert {:ok, signal} = Catalog.decode(catalog, Jason.encode!(wire))
      assert signal.extensions[key] == true

      unknown = wire |> Map.put("type", type) |> Map.put("dataschema", schema)
      assert_error(Catalog.decode(catalog, Jason.encode!(unknown)), :unknown_type)
      assert_error(Catalog.decode(catalog, put_in(wire, ["data", key], "unknown")), :invalid_data)

      for name <- names do
        assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
      end
    end

    test "uses existing envelope key normalization", %{catalog: catalog} do
      wire = %{
        id: "external-id",
        specversion: "1.0.2",
        source: "/remote",
        type: TemperatureMeasured.type(),
        data: %{"celsius" => 10}
      }

      assert {:ok, decoded} = Catalog.decode(catalog, wire)
      assert decoded.id == "external-id"
      assert decoded.specversion == "1.0"
      assert decoded.data == %{"celsius" => 10, "unit" => "C"}
      assert_error(Catalog.decode(catalog, Map.put(wire, "id", "other")), :decode_failed)
    end

    test "retains schema-owned data key and value rules" do
      catalog = Catalog.new!([StrictAtomKeys, CoercedKeys])
      strict = StrictAtomKeys.new!(%{value: 1})
      assert {:ok, ^strict} = Catalog.validate(catalog, strict)

      assert_error(
        Catalog.decode(catalog, %{Jido.Signal.Codec.to_map(strict) | "data" => %{"value" => 1}}),
        :invalid_data
      )

      wire =
        Signal.new!(CoercedKeys.type(), %{"nested" => %{"value" => 1}}, source: "/wire")
        |> Jido.Signal.Codec.to_map()

      assert {:ok, decoded} = Catalog.decode(catalog, Jason.encode!(wire))
      assert decoded.data == %{"nested" => %{value: 1}}

      assert_error(
        Catalog.decode(catalog, put_in(wire, ["data", "nested", "value"], "1")),
        :invalid_data
      )
    end

    test "preserves bytes and explicit Base64 state" do
      catalog = Catalog.new!([BinaryData])

      for bytes <- [<<0, 255>>, "hello"] do
        wire = %{
          "specversion" => "1.0",
          "id" => "bytes",
          "source" => "/wire",
          "type" => BinaryData.type(),
          "data_base64" => Base.encode64(bytes)
        }

        assert {:ok, signal} = Catalog.decode(catalog, Jason.encode!(wire))
        assert signal.data == bytes
        assert signal.data_base64?
        assert Jido.Signal.Codec.to_map(signal) == wire
      end
    end

    test "rejects malformed envelopes and context without a fallback", %{catalog: catalog} do
      wire = Jido.Signal.Codec.to_map(message())

      for invalid <- [
            Map.delete(wire, "id"),
            Map.delete(wire, "specversion"),
            Map.put(wire, "badName", "x"),
            Map.put(wire, "extensions", %{}),
            Map.put(wire, "data_base64", "a"),
            %{1 => "invalid key"}
          ] do
        assert_error(Catalog.decode(catalog, invalid), :decode_failed)
        assert_error(Catalog.decode(catalog, Jason.encode!(invalid)), :decode_failed)
      end
    end

    test "rejects invalid shapes and JSON batches", %{catalog: catalog} do
      for input <- [nil, 1, [], message()] do
        assert_error(Catalog.decode(catalog, input), :invalid_input)
      end

      for json <- ["[", "null", "10", "[]", Jason.encode!([Jido.Signal.Codec.to_map(message())])] do
        assert_error(Catalog.decode(catalog, json), :decode_failed)
      end

      assert_error(Catalog.decode(nil, Jido.Signal.Codec.to_map(message())), :invalid_input)
    end

    test "forwards binary format and size options", %{catalog: catalog} do
      signal = message()
      json = Jido.Signal.Codec.serialize!(signal)
      assert {:ok, ^signal} = Catalog.decode(catalog, json, max_payload_bytes: byte_size(json))
      error = assert_error(Catalog.decode(catalog, json, max_payload_bytes: 1), :decode_failed)
      assert error.details.reason == {:payload_too_large, byte_size(json), 1}

      binary = Jido.Signal.Codec.serialize!(signal, format: :erlang_term)
      assert {:ok, ^signal} = Catalog.decode(catalog, binary, format: :erlang_term)
      assert_error(Catalog.decode(catalog, json, format: :unknown), :decode_failed)
      assert_error(Catalog.decode(catalog, json, [:invalid]), :decode_failed)
      assert_error(Catalog.decode(catalog, json, nil), :decode_failed)

      assert_error(
        Catalog.decode(catalog, Jido.Signal.Codec.to_map(signal), max_payload_bytes: 1),
        :invalid_options
      )
    end
  end

  def faulty_validator(:raise, _opts), do: raise(ArgumentError, "schema failed")
  def faulty_validator(:throw, _opts), do: throw(:schema_failed)
  def faulty_validator(:exit, _opts), do: exit(:schema_failed)

  def normalize_text(text, _opts) when is_binary(text), do: %{"text" => text}
  def normalize_text(data, _opts), do: data

  def change_data("null", _opts), do: nil
  def change_data("binary", _opts), do: <<255>>
  def change_data("text", _opts), do: "TEXT"
  def float_value(value, _opts), do: value / 1

  defp message do
    MessageReceived.new!(%{"text" => "hello", "room" => "one"},
      id: "provider-fact-1",
      source: "/remote",
      subject: "room/one",
      time: "2026-10-12t12:03:04.123456z",
      datacontenttype: "application/json",
      extensions: %{
        "traceparent" => "00-12345678901234567890123456789012-1234567890123456-01",
        "attempt" => 1
      }
    )
  end

  defp assert_error(result, code) do
    assert {:error, %ValidationError{} = error} = result
    assert error.details.code == code
    error
  end
end
