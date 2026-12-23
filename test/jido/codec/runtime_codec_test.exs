defmodule Jido.Codec.RuntimeCodecTest do
  use Covenant.Case, component: "jido.codec", async: false

  @moduletag obligation: "jido.codec.I2"

  alias Jido.Codec.Issue
  alias Jido.Flow
  alias Jido.Flow.Ref

  defmodule Echo do
    use Jido.Action, id: "tests/actions/runtime-echo", name: "runtime_echo"
    @impl true
    def run(params, _context), do: {:ok, params}
  end

  defmodule CrashingCodec do
    @behaviour Jido.Codec.Contract
    def type, do: "tests.crashing"
    def version, do: 1
    def target, do: nil
    def decode(_document, _registry), do: throw(:codec_bug)
  end

  defmodule InvalidSuccessCodec do
    @behaviour Jido.Codec.Contract
    def type, do: "tests.invalid-success"
    def version, do: 1
    def target, do: nil
    def decode(_document, _registry), do: {:ok, %{not: :a_struct}}
  end

  defmodule IssueCodec do
    @behaviour Jido.Codec.Contract
    def type, do: "tests.issue"
    def version, do: 1
    def target, do: nil

    def decode(_document, _registry),
      do: {:error, [Issue.new(:codec_issue, ["field"], "codec issue")]}
  end

  defmodule RaisingCodec do
    @behaviour Jido.Codec.Contract
    def type, do: "tests.raising"
    def version, do: 1
    def target, do: nil
    def decode(_document, _registry), do: raise(ArgumentError, "decode bug")
  end

  defmodule Captured do
    defstruct [:value]
  end

  defmodule ExternalValue do
    defstruct [:value]
  end

  defmodule ExternalCodec do
    @behaviour Jido.Codec.Contract
    alias Jido.Codec.RuntimeCodecTest.ExternalValue

    def type, do: "tests.external"
    def version, do: 1
    def target, do: ExternalValue

    def encode(%ExternalValue{value: value}, _registry),
      do: {:ok, %{"type" => type(), "vsn" => version(), "value" => value}}

    def decode(%{"type" => "tests.external", "vsn" => 1, "value" => value}, _registry),
      do: {:ok, %ExternalValue{value: value}}
  end

  defmodule FaultyEncodeCodec do
    @behaviour Jido.Codec.Contract
    alias Jido.Codec.RuntimeCodecTest.ExternalValue

    def type, do: "tests.faulty-encode"
    def version, do: 1
    def target, do: ExternalValue

    def encode(%ExternalValue{value: :raise}, _registry), do: raise(ArgumentError, "encode bug")
    def encode(%ExternalValue{value: :throw}, _registry), do: throw(:encode_bug)
    def encode(%ExternalValue{value: :struct}, _registry), do: {:ok, %ExternalValue{}}
    def encode(%ExternalValue{value: :wrong_type}, _registry), do: {:ok, %{"type" => "tests.other", "vsn" => 1}}
    def encode(%ExternalValue{value: :untyped}, _registry), do: {:ok, %{"value" => 1}}
    def encode(%ExternalValue{value: :tuple}, _registry), do: {:ok, %{"type" => type(), "vsn" => 1, "v" => {1}}}

    def encode(%ExternalValue{value: :invalid}, _registry),
      do: {:error, Jido.Codec.Error.invalid(:bad_value, "bad value", %{field: :value})}

    def encode(%ExternalValue{value: :foreign}, _registry),
      do: {:error, Jido.Codec.Document.Error.exception(reason: :depth, message: "too deep", path: ["a"], details: %{})}

    def encode(%ExternalValue{value: :internal}, _registry),
      do: raise(Jido.Codec.Error.internal(:store_down, "store down", %{retry: true}))

    def decode(_document, _registry), do: {:ok, %ExternalValue{}}
  end

  defmodule CaptureCodec do
    @behaviour Jido.Codec.Contract
    def type, do: "tests.capture"
    def version, do: 1
    def target, do: nil

    def decode(%{"value" => value}, _registry),
      do: {:ok, %Captured{value: value}}
  end

  defmodule MetadataCrashCodec do
    @behaviour Jido.Codec.Contract
    def type, do: raise("metadata bug")
    def version, do: 1
    def target, do: Jido.Flow
    def decode(_document, _registry), do: {:ok, %URI{}}
    def encode(_value, _registry), do: {:ok, %{}}
  end

  setup do
    previous = :persistent_term.get({:jido, :catalog}, :not_ready)

    on_exit(fn ->
      if previous == :not_ready,
        do: :persistent_term.erase({:jido, :catalog}),
        else: :persistent_term.put({:jido, :catalog}, previous)
    end)

    :ok =
      Jido.Catalog.Discovery.refresh(
        applications: [],
        modules: [
          {CaptureCodec, :jido},
          {CrashingCodec, :jido},
          {ExternalCodec, :jido},
          {InvalidSuccessCodec, :jido},
          {IssueCodec, :jido},
          {RaisingCodec, :jido},
          {Echo, :jido},
          {Jido.Flow.Codec, :jido}
        ]
      )

    %{catalog: Jido.Catalog.Discovery.catalog()}
  end

  test "uses Discovery only when routing needs the published Catalog", %{catalog: catalog} do
    snapshot = :persistent_term.get({:jido, :catalog})
    :persistent_term.erase({:jido, :catalog})
    assert {:ok, _document} = Jido.Codec.encode(flow(), catalog: catalog)

    assert {:ok, %{"type" => "tests.external", "vsn" => 1, "value" => "explicit"}} =
             Jido.Codec.encode(%ExternalValue{value: "explicit"}, codec: ExternalCodec)

    assert {:ok, %{"type" => "jido.flow", "vsn" => 2, "name" => "offline_timer"}} =
             Jido.Codec.encode(catalog_free_flow())

    assert {:error, [%Issue{code: :invalid_json}]} = Jido.Codec.decode_json("{")
    assert {:error, [%Issue{code: :invalid_document}]} = Jido.Codec.decode([])

    assert {:error, %Jido.Codec.Error.InternalError{code: :catalog_not_ready}} =
             Jido.Codec.encode(flow())

    assert {:error, %Jido.Codec.Error.InternalError{code: :catalog_not_ready}} =
             Jido.Codec.encode_json(flow())

    assert {:error, %Jido.Codec.Error.InternalError{code: :catalog_not_ready}} =
             Jido.Codec.encode(%ExternalValue{value: "indexed"})

    :persistent_term.put({:jido, :catalog}, {:error, :scan_failed})

    assert {:ok, %{"type" => "tests.external", "vsn" => 1, "value" => "explicit"}} =
             Jido.Codec.encode(%ExternalValue{value: "explicit"}, codec: ExternalCodec)

    assert {:ok, %{"type" => "jido.flow", "vsn" => 2, "name" => "offline_timer"}} =
             Jido.Codec.encode(catalog_free_flow())

    assert {:error,
            %Jido.Codec.Error.InternalError{
              code: :catalog_build_failed,
              details: %{reason: :scan_failed}
            }} = Jido.Codec.encode(flow())

    assert {:error,
            %Jido.Codec.Error.InternalError{
              code: :catalog_build_failed,
              details: %{reason: :scan_failed}
            }} = Jido.Codec.encode(%ExternalValue{value: "indexed"})

    :persistent_term.put({:jido, :catalog}, snapshot)
    assert {:ok, document} = Jido.Codec.encode(flow())
    assert {:ok, %Flow{}} = Jido.Codec.decode(document)
  end

  test "encodes and decodes a Flow", %{catalog: catalog} do
    flow = flow()
    assert {:ok, document} = Jido.Codec.encode(flow, catalog: catalog)
    assert {:ok, json} = Jido.Codec.encode_json(flow, catalog: catalog)
    assert Jason.decode!(json) == document

    assert {:ok, ^flow} = Jido.Codec.decode_json(json, catalog: catalog)
  end

  test "uses the Codec Index fallback for an external codec without a protocol implementation", %{
    catalog: catalog
  } do
    value = %ExternalValue{value: "runtime"}

    assert Jido.Codec.Encoder.codec(value) == :error
    assert {:ok, document} = Jido.Codec.encode(value, catalog: catalog)
    assert document == %{"type" => "tests.external", "vsn" => 1, "value" => "runtime"}
    assert {:ok, ^value} = Jido.Codec.decode(document, catalog: catalog)
  end

  test "rejects unsupported encode values", %{catalog: catalog} do
    assert {:error, %Jido.Codec.Error.InvalidError{code: :unsupported_value}} =
             Jido.Codec.encode(:unsupported, catalog: catalog)
  end

  test "applies the JSON byte limit", %{catalog: catalog} do
    {:ok, document} = Jido.Codec.encode(flow(), catalog: catalog)
    size = document |> Jason.encode!() |> byte_size()

    assert {:ok, ^document} =
             Jido.Codec.encode(flow(), catalog: catalog, maximum_json_bytes: size)

    assert {:error, %Jido.Codec.Error.InvalidError{code: :document_too_large}} =
             Jido.Codec.encode(flow(),
               catalog: catalog,
               maximum_json_bytes: size - 1
             )

    assert {:error, [%Issue{code: :bytes}]} =
             Jido.Codec.decode(document,
               catalog: catalog,
               maximum_json_bytes: size - 1
             )
  end

  test "reports a missing version without a repair system", %{catalog: catalog} do
    {:ok, document} = Jido.Codec.encode(flow(), catalog: catalog)

    assert {:error,
            [
              %Issue{
                code: :missing_document_vsn,
                path: ["vsn"],
                details: %{supported_vsns: [2]}
              }
            ]} = Jido.Codec.decode(Map.delete(document, "vsn"), catalog: catalog)
  end

  test "contains codec failures and invalid returns", %{catalog: catalog} do
    assert {:error,
            [
              %Issue{
                code: :codec_failure,
                details: %{failure_kind: :throw, reason: ":codec_bug"}
              }
            ]} =
             Jido.Codec.decode(
               %{"type" => "tests.crashing", "vsn" => 1},
               catalog: catalog
             )

    assert {:error, [%Issue{code: :invalid_codec_return}]} =
             Jido.Codec.decode(
               %{"type" => "tests.invalid-success", "vsn" => 1},
               catalog: catalog
             )
  end

  test "contains explicit codec metadata failures", %{catalog: catalog} do
    assert {:error,
            [
              %Issue{
                code: :codec_failure,
                details: %{failure_kind: :error, reason: "metadata bug"}
              }
            ]} =
             Jido.Codec.decode(
               %{"type" => "tests.crashing-metadata", "vsn" => 1},
               catalog: catalog,
               codec: MetadataCrashCodec
             )

    assert {:error, %Jido.Codec.Error.InternalError{code: :codec_failure}} =
             Jido.Codec.encode(flow(), catalog: catalog, codec: MetadataCrashCodec)
  end

  test "contains encode failures and names each invalid encoded document", %{catalog: catalog} do
    encode = fn value -> Jido.Codec.encode(%ExternalValue{value: value}, catalog: catalog, codec: FaultyEncodeCodec) end
    alias Jido.Codec.Error.{InternalError, InvalidError}

    assert {:error,
            %InternalError{
              code: :codec_failure,
              details: %{codec: FaultyEncodeCodec, failure_kind: :error, reason: "encode bug"}
            }} = encode.(:raise)

    assert {:error, %InternalError{code: :codec_failure, details: %{failure_kind: :throw, reason: ":encode_bug"}}} =
             encode.(:throw)

    assert {:error, %InternalError{code: :invalid_codec_return, details: %{codec: FaultyEncodeCodec}}} =
             encode.(:struct)

    assert {:error,
            %InvalidError{code: :unsupported_document, message: "document codec returned the wrong type or vsn"}} =
             encode.(:wrong_type)

    assert {:error, %InvalidError{code: :invalid_document, message: "codec returned an invalid document"}} =
             encode.(:untyped)

    assert {:error, %InvalidError{code: :invalid_document, message: "codec document is not JSON-compatible"}} =
             encode.(:tuple)

    assert {:error, %InvalidError{code: :bad_value, details: %{field: :value}}} = encode.(:invalid)
    assert {:error, %InvalidError{code: :depth, message: "too deep", details: %{path: ["a"]}}} = encode.(:foreign)
    assert {:error, %InternalError{code: :store_down, details: %{retry: true}}} = encode.(:internal)
  end

  test "preserves ordered issues returned by a codec", %{catalog: catalog} do
    assert {:error, [%Issue{code: :codec_issue, path: ["field"]}]} =
             Jido.Codec.decode(
               %{"type" => "tests.issue", "vsn" => 1},
               catalog: catalog
             )
  end

  test "copies retained JSON strings", %{catalog: catalog} do
    value = String.duplicate("v", 128)

    json =
      Jason.encode!(%{
        "type" => "tests.capture",
        "vsn" => 1,
        "value" => value,
        "padding" => String.duplicate("x", 1_000_000)
      })

    assert {:ok, %Captured{value: decoded}} =
             Jido.Codec.decode_json(json, catalog: catalog)

    assert decoded == value
    assert :binary.referenced_byte_size(decoded) == byte_size(decoded)
  end

  test "rejects duplicate JSON object keys", %{catalog: catalog} do
    json = ~s({"type":"tests.capture","vsn":1,"value":"first","value":"second"})

    assert {:error,
            [
              %Issue{
                code: :duplicate_key,
                path: ["value"],
                details: %{key: "value"}
              }
            ]} = Jido.Codec.decode_json(json, catalog: catalog)
  end

  test "bounds ordered JSON conversion before codec dispatch", %{catalog: catalog} do
    deep_json =
      ~s({"type":"tests.capture","vsn":1,"value":) <>
        String.duplicate("[", 101) <> "null" <> String.duplicate("]", 101) <> "}"

    wide_json =
      Jason.encode!(%{
        "type" => "tests.capture",
        "vsn" => 1,
        "value" => List.duplicate(nil, 10_001)
      })

    many_nodes_json =
      Jason.encode!(%{
        "type" => "tests.capture",
        "vsn" => 1,
        "value" => List.duplicate(List.duplicate(nil, 10_000), 10)
      })

    for {json, code} <- [
          {deep_json, :depth},
          {wide_json, :collection},
          {many_nodes_json, :nodes}
        ] do
      assert {:error, [%Issue{code: ^code}]} =
               Jido.Codec.decode_json(json, catalog: catalog)
    end
  end

  test "returns classified Splode errors" do
    invalid = Jido.Codec.Error.invalid(:invalid_document, "invalid")
    internal = Jido.Codec.Error.internal(:codec_failure, "failed")

    assert %Jido.Codec.Error.InvalidError{class: :invalid} = invalid
    assert %Jido.Codec.Error.InternalError{class: :internal} = internal
    assert Jido.Codec.Error.splode_error?(invalid)
    assert Jido.Codec.Error.splode_error?(internal)

    assert %Jido.Codec.Error.Invalid{
             errors: [%Jido.Codec.Error.InvalidError{code: :invalid_document}]
           } = Jido.Codec.Error.to_class([invalid])
  end

  test "rejects malformed envelopes", %{catalog: catalog} do
    cases = [
      {fn -> Jido.Codec.decode_json("{", catalog: catalog) end, :invalid_json},
      {fn -> Jido.Codec.decode(%{"vsn" => 1}, catalog: catalog) end, :missing_document_type},
      {fn -> Jido.Codec.decode([], catalog: catalog) end, :invalid_document},
      {fn ->
         Jido.Codec.decode(%{"type" => "jido.flow", "vsn" => 0}, catalog: catalog)
       end, :invalid_document_vsn}
    ]

    for {validate, code} <- cases do
      assert {:error, [%Issue{code: ^code}]} = validate.()
    end
  end

  test "names the path and supported versions of each unroutable document", %{catalog: catalog} do
    for {document, opts, code, path, supported} <- [
          {%{"type" => 7, "vsn" => 1}, [], :invalid_document_type, ["type"], nil},
          {%{"type" => 7}, [], :invalid_document_type, ["type"], nil},
          {%{"type" => "tests.unknown", "vsn" => 1}, [], :unsupported_document, ["type"], []},
          {%{"type" => "jido.flow", "vsn" => 9}, [], :unsupported_document, ["vsn"], [2]},
          {%{"type" => "tests.external", "vsn" => 2}, [codec: ExternalCodec], :unsupported_document, ["vsn"], [1]},
          {%{"type" => "tests.other", "vsn" => 1}, [codec: ExternalCodec], :unsupported_document, ["type"], []},
          {%{"type" => "tests.other"}, [codec: ExternalCodec], :missing_document_vsn, ["vsn"], []}
        ] do
      assert {:error, [%Issue{code: ^code, path: ^path, details: details}]} =
               Jido.Codec.decode(document, [catalog: catalog] ++ opts)

      if supported, do: assert(details.supported_vsns == supported)
    end

    assert {:error, [%Issue{code: :codec_failure, details: %{failure_kind: :error, reason: "decode bug"}}]} =
             Jido.Codec.decode(%{"type" => "tests.raising", "vsn" => 1}, catalog: catalog)

    assert {:ok, %ExternalValue{value: 3}} =
             Jido.Codec.decode(%{"type" => "tests.external", "vsn" => 1, "value" => 3},
               catalog: catalog,
               codec: ExternalCodec
             )
  end

  test "rejects malformed codec options before reading the document", %{catalog: catalog} do
    assert_raise ArgumentError, "codec options must be a keyword list, got: %{}", fn ->
      Jido.Codec.decode(%{"type" => "jido.flow", "vsn" => 2}, %{})
    end

    assert_raise ArgumentError, "maximum_json_bytes must be a positive integer", fn ->
      Jido.Codec.decode(%{"type" => "jido.flow", "vsn" => 2}, catalog: catalog, maximum_json_bytes: 0)
    end
  end

  defp flow do
    Flow.new!(%{
      name: "runtime_json",
      components: [%{name: "echo", kind: :step, action: Echo, params: %{"message" => "hello"}}],
      output: Ref.result("echo")
    })
  end

  defp catalog_free_flow do
    Flow.new!(%{
      name: "offline_timer",
      components: [%{name: "pause", kind: :timer, after_ms: 100}],
      output: Ref.result("pause")
    })
  end
end
