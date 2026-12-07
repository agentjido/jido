defmodule Jido.Signal.Codec.MapTest do
  use Covenant.Case, component: "jido.signal", async: true

  @moduletag obligation: "jido.signal.I3"

  alias Jido.Signal

  @tag obligation: "jido.signal.I3"
  test "does not keep a separate CloudEvents codec module" do
    refute Code.ensure_loaded?(Jido.Signal.Codec.CloudEvents)
  end

  test "parses and emits a complete CloudEvents envelope" do
    map = %{
      "specversion" => "1.0",
      "id" => "123",
      "source" => "/example",
      "type" => "example.event",
      "subject" => "record/123",
      "time" => "2026-08-26T12:00:00Z",
      "datacontenttype" => "application/json",
      "dataschema" => "https://example.com/schema",
      "data" => %{"value" => 1}
    }

    assert {:ok, signal} = Jido.Signal.Codec.from_map(map)
    assert signal.id == "123"
    assert signal.specversion == "1.0"
    assert signal.data == %{"value" => 1}
    assert Jido.Signal.Codec.to_map(signal) == map
  end

  test "does not generate missing required wire attributes" do
    assert {:error, error} =
             Jido.Signal.Codec.from_map(%{"specversion" => "1.0", "source" => "/example"})

    assert error =~ "id"
    assert error =~ "type"

    for map <- [
          %{"id" => "missing-version", "source" => "/example", "type" => "example.event"},
          %{
            "specversion" => nil,
            "id" => "null-version",
            "source" => "/example",
            "type" => "example.event"
          }
        ] do
      assert {:error, error} = Jido.Signal.Codec.from_map(map)
      assert error =~ "specversion is required"
    end
  end

  test "preserves each pre-existing dataschema fragment as part of the wire identity" do
    signal = Signal.new!(type: "legacy.schema", source: "/test")
    wire = Signal.Codec.to_map(signal)

    for uri <- ["https://example.com/schema#one", "https://example.com/schema#two", "https://example.com/schema#"] do
      input = Map.put(wire, "dataschema", uri)
      assert {:ok, decoded} = Signal.Codec.from_map(input)
      assert decoded.dataschema == uri
      assert Signal.Codec.to_map(decoded) == input
    end
  end

  test "normalizes the supported legacy spec version" do
    assert {:ok, signal} =
             Jido.Signal.Codec.from_map(%{
               "specversion" => "1.0.2",
               "id" => "123",
               "source" => "/example",
               "type" => "example.event"
             })

    assert signal.specversion == "1.0"
    assert Jido.Signal.Codec.to_map(signal)["specversion"] == "1.0"
  end

  test "rejects unsupported spec versions" do
    assert {:error, error} =
             Jido.Signal.Codec.from_map(%{
               "specversion" => "0.3",
               "id" => "123",
               "source" => "/example",
               "type" => "example.event"
             })

    assert error =~ "specversion"
  end

  test "rejects invalid map and encoded data boundaries" do
    assert {:error, "parse error: expected a map"} = Jido.Signal.Codec.from_map(:not_a_map)

    wire = %{
      "specversion" => "1.0",
      "id" => "encoded-1",
      "source" => "/example",
      "type" => "example.encoded"
    }

    assert {:error, error} = Jido.Signal.Codec.from_map(Map.put(wire, "data_base64", 123))
    assert error =~ "Base64 string"

    raw_binary = <<131, 255>>

    assert {:ok, signal} =
             Jido.Signal.Codec.from_map(Map.put(wire, "data_base64", Base.encode64(raw_binary)))

    assert signal.data == raw_binary
  end

  test "preserves absent data and explicit null data" do
    wire = %{
      "specversion" => "1.0",
      "id" => "null-data",
      "source" => "/example",
      "type" => "example.null"
    }

    assert {:ok, absent} = Jido.Signal.Codec.from_map(wire)
    refute absent.data_present?
    refute Map.has_key?(Jido.Signal.Codec.to_map(absent), "data")

    assert {:ok, explicit_null} = Jido.Signal.Codec.from_map(Map.put(wire, "data", nil))
    assert explicit_null.data_present?
    assert Map.fetch(Jido.Signal.Codec.to_map(explicit_null), "data") == {:ok, nil}
  end

  test "omits null wire context attributes but preserves null data" do
    wire = %{
      "specversion" => "1.0",
      "id" => "null-context",
      "source" => "/test",
      "type" => "context.null",
      "tenantid" => nil,
      "data" => nil
    }

    assert {:ok, signal} = Jido.Signal.Codec.from_map(wire)
    assert signal.extensions == %{}
    assert Jido.Signal.Codec.to_map(signal) == Map.delete(wire, "tenantid")
    assert {:ok, ^signal} = Jido.Signal.Codec.deserialize(Jason.encode!(wire))
    assert {:error, _} = Signal.new(wire)
    assert {:error, _} = Signal.put_context(signal, "tenantid", nil)
  end

  test "rejects unsupported and colliding attribute keys" do
    assert {:error, error} = Jido.Signal.Codec.from_map(%{{:tuple, :key} => "value"})
    assert error =~ "attribute keys must be atoms or strings"

    assert {:error, error} =
             Jido.Signal.Codec.from_map(%{
               "type" => "string.type",
               type: "atom.type",
               source: "/example",
               id: "collision",
               specversion: "1.0"
             })

    assert error =~ "duplicate attribute"
  end

  test "accepts supported legacy wire markers" do
    for marker <- [nil, 1, 2] do
      assert {:ok, signal} =
               Jido.Signal.Codec.from_map(%{
                 "specversion" => "1.0",
                 "jido_schema_version" => marker,
                 "id" => "legacy-#{inspect(marker)}",
                 "source" => "/example",
                 "type" => "example.legacy"
               })

      refute Map.has_key?(Jido.Signal.Codec.to_map(signal), "jido_schema_version")
    end
  end
end
