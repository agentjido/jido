defmodule Jido.Character.Schema.Personality do
  @moduledoc "Character personality - how the character behaves."

  alias Jido.Character.Schema.Trait

  @trait_schema Zoi.union([
                  Zoi.string(),
                  Trait.schema()
                ])

  alias Jido.Joi

  @schema Zoi.struct(
            __MODULE__,
            %{
              traits: Zoi.array(@trait_schema, max_length: 10) |> Zoi.default([]),
              values: Zoi.array(Zoi.string(), max_length: 10) |> Zoi.default([]),
              quirks: Zoi.array(Zoi.string(), max_length: 10) |> Zoi.default([])
            },
            coerce: true
          )

  @type trait :: String.t() | Trait.t()
  @type t :: unquote(Joi.type_spec(@schema))

  @enforce_keys Joi.enforce_keys(@schema)
  defstruct Joi.struct_fields(@schema)

  @doc "Returns the Zoi schema for Personality"
  @spec schema() :: Zoi.schema()
  def schema, do: @schema

  @doc "Returns the trait schema (string or Trait struct)"
  @spec trait_schema() :: Zoi.schema()
  def trait_schema, do: @trait_schema

  @doc "Builds a `Personality` struct from `attrs`, applying defaults and validating with `schema/0`."
  @spec new(map()) :: {:ok, t()} | {:error, term()}
  def new(attrs \\ %{}), do: Joi.parse(@schema, attrs)

  @doc "Same as `new/1`, but returns the struct and raises `ArgumentError` on invalid input."
  @spec new!(map()) :: t()
  def new!(attrs \\ %{}) do
    case new(attrs) do
      {:ok, personality} -> personality
      {:error, reason} -> raise ArgumentError, "Invalid personality: #{inspect(reason)}"
    end
  end
end
