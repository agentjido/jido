defmodule Jido.Codec do
  @moduledoc """
  Compiles Joi-backed JSON codecs and routes trusted versioned documents.

  `Jido.Codec` exposes two distinct surfaces:

  ## Compile-time schema codecs (`use Jido.Codec`)

  Use `Jido.Codec` in a struct or named-map module after its Joi schema is
  defined. Backed by `Jido.Codec.Compiler` (Reach layer `primitives`), the
  compiler generates `from_map/1`, `from_map!/1`, `decode/1`, `decode!/1`,
  `dump/1`, and `json_schema/0`. Struct codecs also implement the Elixir
  `JSON.Encoder` protocol. Generated decoders enforce `Jido.Codec.Document`
  bounds (byte length, duplicate JSON keys, depth, collection size, node count,
  and proper lists) before Joi validation.

      @schema Jido.Joi.struct(__MODULE__, %{name: Jido.Joi.string()})
      use Jido.Codec, schema: @schema

      @enforce_keys Jido.Joi.enforce_keys(@schema)
      defstruct Jido.Joi.struct_fields(@schema)

  Joi is the only type and validation source. Use `codec/2` only for JSON field
  names, encode or decode callbacks, and nil omission.

  ## Runtime versioned document routing

  The runtime document router (`encode/2`, `encode_json/2`, `decode/2`,
  `decode_json/2`, Reach layer `value_model`) coordinates domain codecs such as
  `Jido.Agent.Codec` and `Jido.Flow.Codec`:

  * route documents by their required string `type` and positive integer `vsn`;
  * select the current writer through an explicit `:codec` or
    `Jido.Codec.Encoder`, with a trusted private codec-index fallback for
    external codecs;
  * contain codec callback failures and return classified `Jido.Codec.Error`
    values on encode or stable ordered `Jido.Codec.Issue` lists on decode;
  * enforce complete-document, JSON byte, duplicate-key, and nesting limits;
  * read the atomically published codec index and `Jido.Catalog` only when
    routing or `:current` reference resolution needs them;
  * resolve stable references through an explicit `:catalog` or the published
    `Jido.Catalog`.

  Domain codecs implement `Jido.Codec.Contract` and own their document fields
  and semantic validation. Catalog Discovery owns module scanning and atomic
  publication. Codec does not own persistence, execution, or automatic
  document upgrades.

  `Jido.Instruction.Compiler` and `Jido.Instruction.Config` own Action and Flow
  declaration compilation. `Jido.Joi.validate_static/1` owns authoring-data
  validation.

  An explicit `:catalog` option bypasses the published Catalog value.
  """

  alias Jido.Catalog
  alias Jido.Codec.{Contract, Document, Error, Index, Issue}

  @doc "Installs a compile-time JSON codec backed by one Joi schema."
  defmacro __using__(opts) do
    Jido.Codec.Compiler.using(opts, __CALLER__)
  end

  @catalog_publication_key {:jido, :catalog}
  @option_keys [:catalog, :codec, :maximum_json_bytes]

  @typedoc "A JSON object produced or consumed by a document codec."
  @type document :: Contract.document()

  @doc """
  Encodes one supported runtime value.

  Selects a codec from `:codec`, `Jido.Codec.Encoder`, or the published codec
  index, and reads the published Catalog only when `:catalog` is omitted and
  the codec resolves a `:current` reference. Returns
  `{:error, %Jido.Codec.Error.InternalError{}}` when a required published
  Catalog or codec index is not ready or failed to build.
  """
  @spec encode(term(), keyword()) :: {:ok, map()} | {:error, Error.t()}
  def encode(value, opts \\ []) do
    opts = options!(opts)
    catalog = catalog_source!(opts)
    maximum_bytes = maximum_json_bytes!(opts)

    encode_published(value, opts, catalog, maximum_bytes)
  end

  defp encode_published(value, opts, catalog, maximum_bytes) do
    with {:ok, codec} <- encoder(value, opts),
         {:ok, document} <- safe_encode(codec, value, catalog),
         :ok <- encoded_document(document, codec, maximum_bytes) do
      {:ok, document}
    end
  rescue
    error in Error.InternalError -> {:error, error}
  end

  @doc "Encodes one supported runtime value as JSON."
  @spec encode_json(term(), keyword()) :: {:ok, String.t()} | {:error, Error.t()}
  def encode_json(value, opts \\ []) do
    with {:ok, document} <- encode(value, opts), do: {:ok, JSON.encode!(document)}
  end

  @doc """
  Decodes one trusted runtime JSON document.

  Routing by document `type` needs the published codec index, and resolving
  references without `:catalog` needs the published Catalog. Until Discovery
  publishes them, this returns an Issue with the code `:catalog_not_ready`
  or `:catalog_build_failed`.
  """
  @spec decode_json(String.t(), keyword()) :: {:ok, struct()} | {:error, [Issue.t()]}
  def decode_json(json, opts \\ []) do
    opts = options!(opts)
    maximum_bytes = maximum_json_bytes!(opts)

    case Document.decode_json(json, maximum_bytes) do
      {:ok, document} -> route_published(document, opts)
      {:error, %Document.Error{} = error} -> document_error(error)
    end
  end

  @doc """
  Decodes one trusted runtime document.

  Returns the same publication Issues as `decode_json/2`.
  """
  @spec decode(term(), keyword()) :: {:ok, struct()} | {:error, [Issue.t()]}
  def decode(document, opts \\ []) do
    opts = options!(opts)
    maximum_bytes = maximum_json_bytes!(opts)

    decode_checked(document, opts, &Document.check_json(&1, maximum_bytes))
  end

  defp decode_checked(document, opts, check) do
    with :ok <- check.(document),
         {:ok, value} <- route_published(document, opts) do
      {:ok, value}
    else
      {:error, %Document.Error{} = error} ->
        document_error(error)

      {:error, issues} when is_list(issues) ->
        {:error, issues}
    end
  end

  defp route_published(document, opts) do
    route(document, opts)
  rescue
    error in Error.InternalError -> issue(error.code, [], error.message, error.details)
  end

  defp route(%{"type" => type, "vsn" => vsn} = document, opts)
       when is_binary(type) and byte_size(type) in 1..255 and is_integer(vsn) and vsn > 0 do
    run_codec(document, type, vsn, catalog!(opts), opts[:codec])
  end

  defp route(%{"type" => type, "vsn" => _vsn}, _opts) when is_binary(type),
    do:
      issue(
        :invalid_document_vsn,
        ["vsn"],
        "codec document vsn must be a positive integer"
      )

  defp route(%{"type" => type}, opts) when is_binary(type) do
    issue(:missing_document_vsn, ["vsn"], "codec document vsn is required", %{
      supported_vsns: supported_versions(type, opts[:codec])
    })
  end

  defp route(%{"type" => type}, _opts) when not is_binary(type),
    do: issue(:invalid_document_type, ["type"], "codec document type must be a string")

  defp route(%{} = document, _opts) when not is_struct(document),
    do: issue(:missing_document_type, ["type"], "codec document type is required")

  defp route(_document, _opts),
    do: issue(:invalid_document, [], "codec document must be a JSON object")

  defp run_codec(document, type, vsn, catalog, nil) do
    index = published_codec_index!()

    case Index.codec(index, type, vsn) do
      {:ok, codec} ->
        safe_decode(codec, document, catalog)

      {:error, :unknown_codec} ->
        supported = Index.versions(index, type)
        path = if supported == [], do: ["type"], else: ["vsn"]

        issue(:unsupported_document, path, "codec document type or vsn is not supported", %{
          type: type,
          vsn: vsn,
          supported_vsns: supported
        })
    end
  end

  defp run_codec(document, type, vsn, catalog, codec) when is_atom(codec) do
    case codec_metadata(codec, :decode) do
      {:ok, %{type: ^type, vsn: ^vsn}} -> safe_decode(codec, document, catalog)
      {:ok, %{type: ^type, vsn: supported_vsn}} -> unsupported_document(type, vsn, [supported_vsn])
      {:ok, _metadata} -> unsupported_document(type, vsn, [])
      {:error, error} -> {:error, [error]}
    end
  end

  defp supported_versions(type, nil), do: Index.versions(published_codec_index!(), type)

  defp supported_versions(type, codec) when is_atom(codec) do
    case codec_metadata(codec, :decode) do
      {:ok, %{type: ^type, vsn: vsn}} -> [vsn]
      _error_or_other_type -> []
    end
  end

  defp safe_decode(codec, document, catalog) do
    case codec.decode(document, catalog) do
      {:ok, %_{} = value} ->
        {:ok, value}

      {:error, issues} when is_list(issues) and issues != [] ->
        if Enum.all?(issues, &Issue.valid?/1),
          do: {:error, issues},
          else: invalid_codec_return(codec)

      _other ->
        invalid_codec_return(codec)
    end
  rescue
    error in Error.InternalError -> issue(error.code, [], error.message, error.details)
    error -> codec_failure(codec, :error, Exception.message(error))
  catch
    kind, reason -> codec_failure(codec, kind, inspect(reason, limit: 20, printable_limit: 1_000))
  end

  defp safe_encode(codec, value, catalog) do
    case codec.encode(value, catalog) do
      {:ok, %{} = document} when not is_struct(document) ->
        {:ok, document}

      {:error, %{__exception__: true} = error} ->
        {:error, public_encode_error(error)}

      _other ->
        {:error,
         Error.internal(
           :invalid_codec_return,
           "document codec returned an invalid value",
           %{codec: codec}
         )}
    end
  rescue
    error in Error.InternalError ->
      {:error, error}

    error ->
      {:error,
       Error.internal(
         :codec_failure,
         "document codec failed",
         %{codec: codec, failure_kind: :error, reason: Exception.message(error)}
       )}
  catch
    kind, reason ->
      {:error,
       Error.internal(
         :codec_failure,
         "document codec failed",
         %{codec: codec, failure_kind: kind, reason: inspect(reason)}
       )}
  end

  defp public_encode_error(%Error.InvalidError{} = error), do: error
  defp public_encode_error(%Error.InternalError{} = error), do: error

  defp public_encode_error(error) do
    details =
      error
      |> Map.get(:details, %{})
      |> normalize_error_details(error)

    code = Map.get(error, :code) || Map.get(error, :reason) || :invalid_value
    message = Exception.message(error)

    if Map.get(error, :class) == :internal,
      do: Error.internal(code, message, details),
      else: Error.invalid(code, message, details)
  end

  defp normalize_error_details(details, error) when is_map(details) do
    case Map.get(error, :path) do
      path when is_list(path) and path != [] -> Map.put_new(details, :path, path)
      _path -> details
    end
  end

  defp normalize_error_details(_details, _error), do: %{}

  defp invalid_codec_return(codec),
    do:
      issue(:invalid_codec_return, [], "document codec returned an invalid value", %{
        codec: codec
      })

  defp codec_failure(codec, kind, reason),
    do:
      issue(:codec_failure, [], "document codec failed", %{
        codec: codec,
        failure_kind: kind,
        reason: reason
      })

  defp encoded_document(%{"type" => type, "vsn" => vsn} = document, codec, maximum_bytes) do
    with :ok <- Document.check_json(document, maximum_bytes),
         {:ok, %{type: ^type, vsn: ^vsn}} <- codec_metadata(codec, :encode) do
      :ok
    else
      {:error, %Document.Error{reason: :bytes, details: details}} ->
        {:error,
         Error.invalid(
           :document_too_large,
           "encoded codec document exceeds its JSON byte limit",
           details
         )}

      {:error, %Document.Error{} = error} ->
        {:error, Error.invalid(:invalid_document, error.message, error.details)}

      {:ok, _metadata} ->
        {:error,
         Error.invalid(
           :unsupported_document,
           "document codec returned the wrong type or vsn"
         )}

      {:error, %Issue{} = issue} ->
        {:error, Error.invalid(issue.code, issue.message, issue.details)}
    end
  end

  defp encoded_document(_document, _codec, _maximum_bytes),
    do: {:error, Error.invalid(:invalid_document, "codec returned an invalid document")}

  defp encoder(value, opts) do
    case opts[:codec] do
      nil ->
        inferred_encoder(value)

      codec when is_atom(codec) ->
        case codec_metadata(codec, :encode) do
          {:ok, _metadata} ->
            {:ok, codec}

          {:error, %Issue{} = issue} ->
            {:error, Error.internal(issue.code, issue.message, issue.details)}
        end

      _other ->
        unsupported_value()
    end
  end

  defp inferred_encoder(value) do
    case Jido.Codec.Encoder.codec(value) do
      {:ok, codec} ->
        {:ok, codec}

      :error ->
        case Index.encoder(published_codec_index!(), value) do
          {:ok, codec} -> {:ok, codec}
          {:error, :unknown_encoder} -> unsupported_value()
        end
    end
  end

  defp codec_metadata(codec, operation) do
    case Contract.metadata(codec, operation) do
      {:ok, metadata} ->
        {:ok, metadata}

      {:error, {:metadata_failure, kind, reason}} ->
        reason =
          if is_exception(reason),
            do: Exception.message(reason),
            else: inspect(reason, limit: 20, printable_limit: 1_000)

        {:error,
         Issue.new(:codec_failure, [], "codec metadata failed",
           details: %{codec: codec, failure_kind: kind, reason: reason}
         )}

      {:error, {:invalid_metadata, _metadata}} ->
        {:error, Issue.new(:invalid_codec, [], "codec metadata is invalid")}

      {:error, :invalid_contract} ->
        {:error, Issue.new(:invalid_codec, [], "codec contract is invalid")}
    end
  end

  defp unsupported_value do
    {:error, Error.invalid(:unsupported_value, "no codec supports this value")}
  end

  defp unsupported_document(type, vsn, supported) do
    path = if supported == [], do: ["type"], else: ["vsn"]

    issue(:unsupported_document, path, "codec document type or vsn is not supported", %{
      type: type,
      vsn: vsn,
      supported_vsns: supported
    })
  end

  defp options!(opts) when is_list(opts), do: Keyword.validate!(opts, @option_keys)

  defp options!(opts),
    do: raise(ArgumentError, "codec options must be a keyword list, got: #{inspect(opts)}")

  defp maximum_json_bytes!(opts) do
    value = Keyword.get_lazy(opts, :maximum_json_bytes, &configured_maximum_json_bytes/0)

    if is_integer(value) and value > 0,
      do: value,
      else: raise(ArgumentError, "maximum_json_bytes must be a positive integer")
  end

  defp configured_maximum_json_bytes do
    :jido
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:maximum_json_bytes, Document.default_maximum_json_bytes())
  end

  defp catalog_source!(opts) do
    case Keyword.get(opts, :catalog) do
      nil ->
        :current

      %Catalog{} = catalog ->
        catalog

      value ->
        raise ArgumentError, "Catalog is invalid: #{inspect(value)}"
    end
  end

  defp catalog!(opts) do
    case catalog_source!(opts) do
      :current ->
        _catalog = current_catalog!()
        :current

      %Catalog{} = catalog ->
        catalog
    end
  end

  @doc false
  @spec current_catalog!() :: Catalog.t()
  def current_catalog! do
    case :persistent_term.get(@catalog_publication_key, :not_ready) do
      %{catalog: %Catalog{} = catalog} -> catalog
      {:error, reason} -> raise_catalog_build_failed(reason)
      :not_ready -> raise_catalog_not_ready()
    end
  end

  defp published_codec_index! do
    case :persistent_term.get(@catalog_publication_key, :not_ready) do
      %{codecs: %Index{} = index} -> index
      {:error, reason} -> raise_catalog_build_failed(reason)
      :not_ready -> raise_catalog_not_ready()
    end
  end

  defp raise_catalog_build_failed(reason) do
    raise Error.internal(
            :catalog_build_failed,
            "Catalog build failed: #{inspect(reason)}",
            %{reason: reason}
          )
  end

  defp raise_catalog_not_ready do
    raise Error.internal(:catalog_not_ready, "Catalog is not ready")
  end

  defp document_error(%Document.Error{} = error),
    do: {:error, [Issue.new(error.reason, error.path, error.message, details: error.details)]}

  defp issue(code, path, message, details \\ %{}),
    do: {:error, [Issue.new(code, path, message, details: details)]}
end
