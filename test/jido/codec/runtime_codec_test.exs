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

  defmodule ForeignError do
    defexception [:message, :class, :code, :reason, :details, :path]
  end

  defmodule ProbeValue do
    defstruct [:mode]
  end

  defmodule ProbeCodec do
    @behaviour Jido.Codec.Contract
    alias Jido.Codec.Error
    alias Jido.Codec.RuntimeCodecTest.{Captured, ForeignError, ProbeValue}

    def type, do: "tests.probe"
    def version, do: 1
    def target, do: ProbeValue

    def encode(%ProbeValue{mode: mode}, _registry), do: encoded(mode)

    defp encoded(:not_ok), do: :not_ok
    defp encoded(:raise), do: raise("encode bug")
    defp encoded(:throw), do: throw(:encode_bug)
    defp encoded(:invalid), do: {:error, Error.invalid(:bad_value, "bad value", %{field: "mode"})}
    defp encoded(:internal), do: {:error, Error.internal(:store_down, "store down")}

    defp encoded(:foreign_internal),
      do: {:error, %ForeignError{message: "foreign", class: :internal, code: :foreign, details: %{a: 1}, path: ["x"]}}

    defp encoded(:foreign_reason),
      do: {:error, %ForeignError{message: "reason only", reason: :because, details: :not_a_map}}

    defp encoded(:foreign_plain), do: {:error, %ForeignError{message: "plain", details: %{}, path: []}}
    defp encoded(:wrong_type), do: {:ok, %{"type" => "tests.other", "vsn" => 1}}
    defp encoded(:not_json), do: {:ok, %{"type" => "tests.probe", "vsn" => 1, "value" => {:tuple}}}
    defp encoded(:no_type), do: {:ok, %{"vsn" => 1}}

    def decode(%{"mode" => mode}, _registry) do
      case mode do
        "bad_issues" -> {:error, [:not_an_issue]}
        "internal" -> raise Error.internal(:catalog_not_ready, "Catalog is not ready", %{source: "probe"})
        "raise" -> raise ArgumentError, "decode bug"
        "ok" -> {:ok, %Captured{value: "probe"}}
      end
    end
  end

  defmodule ThrowingMetadataCodec do
    @behaviour Jido.Codec.Contract
    def type, do: throw(:metadata_bug)
    def version, do: 1
    def target, do: nil
    def decode(_document, _registry), do: {:ok, %URI{}}
  end

  defmodule InvalidMetadataCodec do
    @behaviour Jido.Codec.Contract
    def type, do: ""
    def version, do: 1
    def target, do: nil
    def decode(_document, _registry), do: {:ok, %URI{}}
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

  test "classifies encode callback failures and invalid documents", %{catalog: catalog} do
    alias Jido.Codec.Error.{InternalError, InvalidError}

    encode = &Jido.Codec.encode(%ProbeValue{mode: &1}, catalog: catalog, codec: ProbeCodec)

    assert {:error,
            %InternalError{
              code: :invalid_codec_return,
              message: "document codec returned an invalid value",
              details: %{codec: ProbeCodec}
            }} = encode.(:not_ok)

    assert {:error,
            %InternalError{
              code: :codec_failure,
              details: %{codec: ProbeCodec, failure_kind: :error, reason: "encode bug"}
            }} = encode.(:raise)

    assert {:error,
            %InternalError{
              code: :codec_failure,
              details: %{codec: ProbeCodec, failure_kind: :throw, reason: ":encode_bug"}
            }} = encode.(:throw)

    assert {:error, %InvalidError{code: :bad_value, message: "bad value", details: %{field: "mode"}}} =
             encode.(:invalid)

    assert {:error, %InternalError{code: :store_down, message: "store down"}} = encode.(:internal)

    assert {:error, %InternalError{code: :foreign, message: "foreign", details: %{a: 1, path: ["x"]}}} =
             encode.(:foreign_internal)

    assert {:error, %InvalidError{code: :because, message: "reason only", details: %{}}} =
             encode.(:foreign_reason)

    assert {:error, %InvalidError{code: :invalid_value, message: "plain", details: %{}}} =
             encode.(:foreign_plain)

    assert {:error,
            %InvalidError{
              code: :unsupported_document,
              message: "document codec returned the wrong type or vsn"
            }} = encode.(:wrong_type)

    assert {:error, %InvalidError{code: :invalid_document}} = encode.(:not_json)

    assert {:error, %InvalidError{code: :invalid_document, message: "codec returned an invalid document"}} =
             encode.(:no_type)
  end

  test "classifies decode callback failures", %{catalog: catalog} do
    decode =
      &Jido.Codec.decode(%{"type" => "tests.probe", "vsn" => 1, "mode" => &1}, catalog: catalog, codec: ProbeCodec)

    assert {:ok, %Captured{value: "probe"}} = decode.("ok")

    assert {:error,
            [
              %Issue{
                code: :invalid_codec_return,
                path: [],
                message: "document codec returned an invalid value",
                details: %{codec: ProbeCodec}
              }
            ]} = decode.("bad_issues")

    assert {:error,
            [%Issue{code: :catalog_not_ready, path: [], message: "Catalog is not ready", details: %{source: "probe"}}]} =
             decode.("internal")

    assert {:error,
            [
              %Issue{
                code: :codec_failure,
                details: %{codec: ProbeCodec, failure_kind: :error, reason: "decode bug"}
              }
            ]} = decode.("raise")

    assert {:error,
            [
              %Issue{
                code: :unsupported_document,
                path: ["vsn"],
                details: %{type: "tests.probe", vsn: 2, supported_vsns: [1]}
              }
            ]} = Jido.Codec.decode(%{"type" => "tests.probe", "vsn" => 2}, catalog: catalog, codec: ProbeCodec)

    assert {:error,
            [
              %Issue{
                code: :unsupported_document,
                path: ["type"],
                details: %{type: "tests.other", vsn: 1, supported_vsns: []}
              }
            ]} = Jido.Codec.decode(%{"type" => "tests.other", "vsn" => 1}, catalog: catalog, codec: ProbeCodec)
  end

  test "routes unknown published types and versions with their supported versions", %{catalog: catalog} do
    assert {:error,
            [
              %Issue{
                code: :unsupported_document,
                path: ["type"],
                message: "codec document type or vsn is not supported",
                details: %{type: "tests.unknown", vsn: 1, supported_vsns: []}
              }
            ]} = Jido.Codec.decode(%{"type" => "tests.unknown", "vsn" => 1}, catalog: catalog)

    assert {:error,
            [
              %Issue{
                code: :unsupported_document,
                path: ["vsn"],
                details: %{type: "tests.issue", vsn: 2, supported_vsns: [1]}
              }
            ]} = Jido.Codec.decode(%{"type" => "tests.issue", "vsn" => 2}, catalog: catalog)

    assert {:error,
            [%Issue{code: :invalid_document_type, path: ["type"], message: "codec document type must be a string"}]} =
             Jido.Codec.decode(%{"type" => 1, "vsn" => 1}, catalog: catalog)
  end

  test "reports invalid explicit codecs and options", %{catalog: catalog} do
    assert {:error,
            [
              %Issue{
                code: :codec_failure,
                message: "codec metadata failed",
                details: %{codec: ThrowingMetadataCodec, failure_kind: :throw, reason: ":metadata_bug"}
              }
            ]} = Jido.Codec.decode(%{"type" => "tests.any", "vsn" => 1}, catalog: catalog, codec: ThrowingMetadataCodec)

    assert {:error, [%Issue{code: :invalid_codec, message: "codec metadata is invalid"}]} =
             Jido.Codec.decode(%{"type" => "tests.any", "vsn" => 1}, catalog: catalog, codec: InvalidMetadataCodec)

    assert {:error, [%Issue{code: :invalid_codec, message: "codec contract is invalid"}]} =
             Jido.Codec.decode(%{"type" => "tests.any", "vsn" => 1}, catalog: catalog, codec: Not.A.Codec)

    assert {:error, [%Issue{code: :missing_document_vsn, details: %{supported_vsns: []}}]} =
             Jido.Codec.decode(%{"type" => "tests.any"}, catalog: catalog, codec: InvalidMetadataCodec)

    assert {:error, %Jido.Codec.Error.InternalError{code: :invalid_codec, message: "codec contract is invalid"}} =
             Jido.Codec.encode(flow(), catalog: catalog, codec: CaptureCodec)

    assert {:error, %Jido.Codec.Error.InvalidError{code: :unsupported_value, message: "no codec supports this value"}} =
             Jido.Codec.encode(flow(), catalog: catalog, codec: "jido.flow")

    assert_raise ArgumentError, "codec options must be a keyword list, got: %{}", fn ->
      Jido.Codec.decode(%{}, %{})
    end

    assert_raise ArgumentError, "maximum_json_bytes must be a positive integer", fn ->
      Jido.Codec.encode(flow(), catalog: catalog, maximum_json_bytes: 0)
    end

    assert_raise ArgumentError, "Catalog is invalid: :wrong", fn ->
      Jido.Codec.encode(flow(), catalog: :wrong)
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
