defmodule Jido.Character.Schema.Voice do
  @moduledoc "Character voice - how the character communicates."

  alias Jido.Joi

  @schema Zoi.struct(
            __MODULE__,
            %{
              tone:
                Zoi.enum([
                  :formal,
                  :casual,
                  :playful,
                  :serious,
                  :warm,
                  :cold,
                  :professional,
                  :friendly
                ])
                |> Zoi.default(:casual),
              style: Zoi.string(max_length: 500) |> Zoi.nullish(),
              vocabulary:
                Zoi.enum([:simple, :technical, :academic, :conversational, :poetic])
                |> Zoi.nullish(),
              expressions: Zoi.array(Zoi.string(), max_length: 20) |> Zoi.default([])
            },
            coerce: true
          )

  @type t :: unquote(Joi.type_spec(@schema))

  @enforce_keys Joi.enforce_keys(@schema)
  defstruct Joi.struct_fields(@schema)

  @doc "Returns the Zoi schema for Voice"
  @spec schema() :: Zoi.schema()
  def schema, do: @schema

  @doc "Builds a `Voice` struct from `attrs`, applying defaults and validating with `schema/0`."
  @spec new(map()) :: {:ok, t()} | {:error, term()}
  def new(attrs \\ %{}), do: Joi.parse(@schema, attrs)

  @doc "Same as `new/1`, but returns the struct and raises `ArgumentError` on invalid input."
  @spec new!(map()) :: t()
  def new!(attrs \\ %{}) do
    case new(attrs) do
      {:ok, voice} -> voice
      {:error, reason} -> raise ArgumentError, "Invalid voice: #{inspect(reason)}"
    end
  end
end
