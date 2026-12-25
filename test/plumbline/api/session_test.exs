# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.SessionTest do
  use Plumbline.APICase, async: true

  public_api Jido.Session do
    @function from_thread: 1
    @function new: 0
    @spec append(t(), Jido.Thread.Entry.t() | [Jido.Thread.Entry.t() | map()] | map() | nil) :: t()
    @spec close(t()) :: t()
    @spec decode!(map() | t()) :: t()
    @spec decode(map() | t()) :: {:error, :invalid_session | :unsupported_version} | {:ok, t()}
    @spec encode(t()) :: map()
    @spec from_thread(Jido.Thread.t(), keyword()) :: t()
    @spec new(keyword()) :: t()
    @spec open?(t()) :: boolean()
    @spec put_metadata(t(), map()) :: t()
    @spec schema() :: Jido.Joi.schema()
    @spec state_schema() :: Jido.Joi.schema()
    @struct created_at: :required,
            id: :required,
            metadata: :optional,
            rev: :optional,
            status: :optional,
            thread: :required,
            updated_at: :required,
            version: :optional
    @type t() :: %Jido.Session{
            created_at: integer(),
            id: binary(),
            metadata: map(),
            rev: integer(),
            status: :closed | :open,
            thread: %Jido.Thread{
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
            },
            updated_at: integer(),
            version: integer()
          }
  end
end
