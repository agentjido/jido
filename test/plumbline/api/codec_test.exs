# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.CodecTest do
  use Plumbline.APICase, async: true

  public_api Jido.Codec do
    @function decode: 1
    @function decode_json: 1
    @function encode: 1
    @function encode_json: 1
    @macro __using__: 1
    @spec decode(term(), keyword()) :: {:error, [Jido.Codec.Issue.t()]} | {:ok, struct()}
    @spec decode_json(String.t(), keyword()) :: {:error, [Jido.Codec.Issue.t()]} | {:ok, struct()}
    @spec encode(term(), keyword()) :: {:error, Jido.Codec.Error.t()} | {:ok, map()}
    @spec encode_json(term(), keyword()) :: {:error, Jido.Codec.Error.t()} | {:ok, String.t()}
    @type document() :: Jido.Codec.Contract.document()
  end

  public_api Jido.Codec.Contract do
    @callback decode(term(), Jido.Catalog.source()) ::
                {:error, [Jido.Codec.Issue.t()]} | {:ok, struct()}
    @callback encode(term(), Jido.Catalog.source()) :: {:error, Exception.t()} | {:ok, document()}
    @callback target() :: module() | nil
    @callback type() :: String.t()
    @callback version() :: pos_integer()
    @optional_callbacks encode: 2
    @type document() :: %{required(String.t()) => term()}
    @type error() ::
            :invalid_contract
            | {:invalid_metadata, term()}
            | {:metadata_failure, :error | :exit | :throw, term()}
    @type operation() :: :decode | :discovery | :encode
  end

  public_api Jido.Codec.Document do
    @spec check(term()) :: :ok | {:error, Jido.Codec.Document.Error.t()}
    @spec check_json(term(), pos_integer()) :: :ok | {:error, Jido.Codec.Document.Error.t()}
    @spec decode_json(term(), pos_integer()) ::
            {:error, Jido.Codec.Document.Error.t()} | {:ok, term()}
  end

  public_api Jido.Codec.Document.Error do
    @function exception: 0
    @spec exception(opts :: Keyword.t()) :: %Jido.Codec.Document.Error{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: term(),
            message: term(),
            path: term(),
            reason: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
    @struct __exception__: :optional,
            bread_crumbs: :optional,
            class: :optional,
            details: :optional,
            message: :optional,
            path: :optional,
            reason: :optional,
            splode: :optional,
            stacktrace: :optional,
            vars: :optional
    @type reason() ::
            :bytes | :collection | :depth | :duplicate_key | :invalid_json | :json | :list | :nodes
    @type t() :: %Jido.Codec.Document.Error{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: map(),
            message: String.t(),
            path: [String.t() | non_neg_integer()],
            reason: reason(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
  end

  public_api Jido.Codec.Encoder do
    @callback codec(term()) :: :error | {:ok, module()}
    @spec codec(term()) :: :error | {:ok, module()}
    @type t() :: term()
  end

  public_api Jido.Codec.Error do
    @function internal: 2
    @function invalid: 2
    @function splode_error?: 2
    @function traverse_errors: 2
    @function unwrap!: 1
    @function unwrap!: 2
    @spec internal(code(), String.t(), map()) :: Jido.Codec.Error.InternalError.t()
    @spec invalid(code(), String.t(), map()) :: Jido.Codec.Error.InvalidError.t()
    @type class() :: %{
            :__struct__ => class_module(),
            :__exception__ => true,
            :errors => [t()],
            :class => error_class(),
            :bread_crumbs => [String.t()],
            :vars => Keyword.t(),
            :stacktrace => Splode.Stacktrace.t() | nil,
            :context => map(),
            optional(atom()) => any()
          }
    @type class_module() ::
            Jido.Codec.Error.Internal | Jido.Codec.Error.Invalid | Splode.Error.Unknown
    @type code() :: atom()
    @type error_class() :: :internal | :invalid | :unknown
    @type t() :: %{
            :__struct__ => module(),
            :__exception__ => true,
            :class => error_class(),
            :bread_crumbs => [String.t()],
            :vars => Keyword.t(),
            :stacktrace => Splode.Stacktrace.t() | nil,
            :context => map(),
            optional(atom()) => any()
          }
  end

  public_api Jido.Codec.Error.InternalError do
    @function exception: 0
    @spec exception(opts :: Keyword.t()) :: %Jido.Codec.Error.InternalError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            code: term(),
            details: term(),
            message: term(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
    @struct __exception__: :optional,
            bread_crumbs: :optional,
            class: :optional,
            code: :optional,
            details: :optional,
            message: :optional,
            path: :optional,
            splode: :optional,
            stacktrace: :optional,
            vars: :optional
    @type t() :: %Jido.Codec.Error.InternalError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            code: atom(),
            details: map(),
            message: String.t(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
  end

  public_api Jido.Codec.Error.InvalidError do
    @function exception: 0
    @spec exception(opts :: Keyword.t()) :: %Jido.Codec.Error.InvalidError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            code: term(),
            details: term(),
            message: term(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
    @struct __exception__: :optional,
            bread_crumbs: :optional,
            class: :optional,
            code: :optional,
            details: :optional,
            message: :optional,
            path: :optional,
            splode: :optional,
            stacktrace: :optional,
            vars: :optional
    @type t() :: %Jido.Codec.Error.InvalidError{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            code: atom(),
            details: map(),
            message: String.t(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
  end

  public_api Jido.Codec.Issue do
    @function new: 3
    @spec new(atom(), [segment()], String.t(), keyword()) :: t()
    @spec to_map(t()) :: map()
    @struct code: :required, details: :optional, message: :required, path: :required
    @type segment() :: String.t() | non_neg_integer()
    @type t() :: %Jido.Codec.Issue{
            code: atom(),
            details: map(),
            message: String.t(),
            path: [segment()]
          }
  end

  public_api Jido.Codec.Reference do
    @spec decode(Jido.Catalog.source(), term()) :: {:error, Jido.Catalog.Error.t()} | {:ok, term()}
    @spec encode(Jido.Catalog.source(), term()) ::
            {:error, Jido.Catalog.Error.t()} | {:ok, %{required(String.t()) => term()}}
    @spec parse(term()) :: {:error, Jido.Catalog.Error.t()} | {:ok, Jido.Catalog.key()}
  end

  public_api Jido.Codec.Term do
    @spec valid?(term()) :: boolean()
    @spec validate(term(), atom() | path()) :: :ok | {:error, path()}
    @type path() :: [term()]
  end

  public_api Jido.Codec.Value do
    @spec decode(term(), Jido.Catalog.source()) :: {:error, Exception.t()} | {:ok, term()}
    @spec encode(term(), Jido.Catalog.source()) :: {:error, Exception.t()} | {:ok, term()}
  end

  public_api Jido.Codec.Value.Error do
    @function exception: 0
    @spec exception(opts :: Keyword.t()) :: %Jido.Codec.Value.Error{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: term(),
            message: term(),
            path: term(),
            reason: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
    @struct __exception__: :optional,
            bread_crumbs: :optional,
            class: :optional,
            details: :optional,
            message: :optional,
            path: :optional,
            reason: :optional,
            splode: :optional,
            stacktrace: :optional,
            vars: :optional
    @type reason() ::
            :atom
            | :collection
            | :depth
            | :duplicate_key
            | :list
            | :map_entry
            | :map_key
            | :string
            | :tag
            | :value
    @type t() :: %Jido.Codec.Value.Error{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: map(),
            message: String.t(),
            path: list(),
            reason: reason(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
  end
end
