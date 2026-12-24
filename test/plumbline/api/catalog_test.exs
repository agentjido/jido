# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.CatalogTest do
  use Plumbline.APICase, async: true

  public_api Jido.Catalog do
    @spec from_targets!(module(), atom(), term()) :: t()
    @spec from_targets(module(), atom(), term()) :: {:error, Jido.Catalog.Error.t()} | {:ok, t()}
    @spec get(t(), String.t(), pos_integer()) :: Jido.Catalog.Entry.t() | nil
    @spec get_by_target(t(), term()) :: Jido.Catalog.Entry.t() | nil
    @spec list(t()) :: [Jido.Catalog.Entry.t()]
    @spec new!(term()) :: t()
    @spec new(term()) :: {:error, Jido.Catalog.Error.t()} | {:ok, t()}
    @spec reference(t(), term()) :: {:error, Jido.Catalog.Error.t()} | {:ok, key()}
    @spec resolve(t(), term()) :: {:error, Jido.Catalog.Error.t()} | {:ok, term()}
    @struct entries: :required, targets: :required
    @type key() :: Jido.Catalog.Entry.ref()
    @type source() :: :current | t()
    @type t() :: %Jido.Catalog{
            entries: %{required(key()) => Jido.Catalog.Entry.t()},
            targets: %{required(term()) => Jido.Catalog.Entry.t()}
          }
  end

  public_api Jido.Catalog.Discovery do
    @function refresh: 0
    @spec bundled_codec(term(), term()) :: {:error, [Jido.Codec.Issue.t()]} | {:ok, module()}
    @spec catalog() :: Jido.Catalog.t()
    @spec get(String.t(), pos_integer()) :: Jido.Catalog.Entry.t() | nil
    @spec get_by_target(term()) :: Jido.Catalog.Entry.t() | nil
    @spec included_plugins() :: [module()]
    @spec list() :: [Jido.Catalog.Entry.t()]
    @spec ready?() :: boolean()
    @spec refresh(keyword()) :: :ok | {:error, term()}
  end

  public_api Jido.Catalog.Entry do
    @spec new!(map() | t()) :: t()
    @spec new(term()) :: {:error, {:invalid_catalog_entry, atom(), term()}} | {:ok, t()}
    @spec reference(t()) :: ref()
    @struct application: :required,
            id: :required,
            provider: :required,
            target: :required,
            vsn: :required
    @type ref() :: {String.t(), pos_integer()}
    @type t() :: %Jido.Catalog.Entry{
            application: atom(),
            id: String.t(),
            provider: module(),
            target: term(),
            vsn: pos_integer()
          }
  end

  public_api Jido.Catalog.Error do
    @function exception: 0
    @spec exception(opts :: Keyword.t()) :: %Jido.Catalog.Error{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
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
            details: :optional,
            message: :optional,
            path: :optional,
            splode: :optional,
            stacktrace: :optional,
            vars: :optional
    @type t() :: %Jido.Catalog.Error{
            __exception__: term(),
            bread_crumbs: term(),
            class: term(),
            details: map(),
            message: String.t(),
            path: term(),
            splode: term(),
            stacktrace: term(),
            vars: term()
          }
  end

  public_api Jido.Catalog.Manifest do
    @spec new!(module(), atom(), term()) :: t()
    @spec new(module(), atom(), term()) :: {:error, term()} | {:ok, t()}
    @struct application: :required, entries: :required, provider: :required
    @type t() :: %Jido.Catalog.Manifest{
            application: atom(),
            entries: [Jido.Catalog.Entry.t()],
            provider: module()
          }
  end
end
