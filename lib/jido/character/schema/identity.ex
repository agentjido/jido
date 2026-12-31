defmodule Jido.Character.Schema.Identity do
  @moduledoc "Character identity - who the character is."

  alias Jido.Joi

  @schema Zoi.struct(
            __MODULE__,
            %{
              age:
                Zoi.union([
                  Zoi.integer() |> Zoi.non_negative(),
                  Zoi.string()
                ])
                |> Zoi.nullish(),
              age_days: Zoi.number() |> Zoi.gte(0) |> Zoi.lt(365) |> Zoi.nullish(),
              background: Zoi.string(max_length: 2000) |> Zoi.nullish(),
              role: Zoi.string(max_length: 200) |> Zoi.nullish(),
              facts: Zoi.array(Zoi.string()) |> Zoi.default([])
            },
            coerce: true
          )

  @type t :: unquote(Joi.type_spec(@schema))

  @enforce_keys Joi.enforce_keys(@schema)
  defstruct Joi.struct_fields(@schema)

  @doc "Returns the Zoi schema for Identity"
  @spec schema() :: Zoi.schema()
  def schema, do: @schema

  @doc "Builds a `Identity` struct from `attrs`, applying defaults and validating with `schema/0`."
  @spec new(map()) :: {:ok, t()} | {:error, term()}
  def new(attrs \\ %{}), do: Joi.parse(@schema, attrs)

  @doc "Same as `new/1`, but returns the struct and raises `ArgumentError` on invalid input."
  @spec new!(map()) :: t()
  def new!(attrs \\ %{}) do
    case new(attrs) do
      {:ok, identity} -> identity
      {:error, reason} -> raise ArgumentError, "Invalid identity: #{inspect(reason)}"
    end
  end
end
