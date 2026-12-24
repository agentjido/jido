# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.ThreadTest do
  use Plumbline.APICase, async: true

  public_api Jido.Thread do
    @function new: 0
    @spec append(t(), Jido.Thread.Entry.t() | [Jido.Thread.Entry.t() | map()] | map() | nil) :: t()
    @spec decode(map() | t()) :: {:error, :invalid_thread | :unsupported_version} | {:ok, t()}
    @spec encode(t()) :: map()
    @spec entry_count(t()) :: non_neg_integer()
    @spec filter_by_kind(nil | t(), Jido.Thread.Entry.kind() | [Jido.Thread.Entry.kind()]) :: [
            Jido.Thread.Entry.t()
          ]
    @spec get_entry(t(), non_neg_integer()) :: Jido.Thread.Entry.t() | nil
    @spec last(t()) :: Jido.Thread.Entry.t() | nil
    @spec new(keyword()) :: t()
    @spec schema() :: Jido.Joi.schema()
    @spec slice(t(), non_neg_integer(), non_neg_integer()) :: [Jido.Thread.Entry.t()]
    @spec to_list(t()) :: [Jido.Thread.Entry.t()]
    @struct created_at: :required,
            entries: :optional,
            id: :required,
            metadata: :optional,
            rev: :optional,
            stats: :optional,
            updated_at: :required,
            version: :optional
    @type t() :: %Jido.Thread{
            created_at: integer(),
            entries: [
              %Jido.Thread.Entry{
                at: integer(),
                id: binary(),
                kind: any(),
                payload: map(),
                refs: map(),
                seq: integer()
              }
            ],
            id: binary(),
            metadata: map(),
            rev: integer(),
            stats: map(),
            updated_at: integer(),
            version: integer()
          }
  end

  public_api Jido.Thread.Entry do
    @spec decode(map() | t()) :: {:error, :invalid_entry} | {:ok, t()}
    @spec encode(t()) :: map()
    @spec new(keyword() | map()) :: t()
    @spec schema() :: Jido.Joi.schema()
    @struct at: :required,
            id: :required,
            kind: :required,
            payload: :optional,
            refs: :optional,
            seq: :required
    @type kind() :: String.t() | atom()
    @type t() :: %Jido.Thread.Entry{
            at: integer(),
            id: binary(),
            kind: any(),
            payload: map(),
            refs: map(),
            seq: integer()
          }
  end
end
