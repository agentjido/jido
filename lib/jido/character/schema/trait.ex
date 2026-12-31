defmodule Jido.Character.Schema.Trait do
  @moduledoc "Personality trait with optional intensity (0.0-1.0)."

  alias Jido.Joi

  @schema Zoi.struct(
            __MODULE__,
            %{
              name: Zoi.string(min_length: 1),
              intensity: Zoi.float() |> Zoi.gte(0) |> Zoi.lte(1) |> Zoi.default(0.5)
            },
            coerce: true
          )

  @type t :: unquote(Joi.type_spec(@schema))

  @enforce_keys Joi.enforce_keys(@schema)
  defstruct Joi.struct_fields(@schema)

  @doc "Returns the Zoi schema for Trait"
  @spec schema() :: Zoi.schema()
  def schema, do: @schema

  @doc "Builds a `Trait` struct from `attrs`, applying defaults and validating with `schema/0`."
  @spec new(map()) :: {:ok, t()} | {:error, term()}
  def new(attrs), do: Joi.parse(@schema, attrs)

  @doc "Same as `new/1`, but returns the struct and raises `ArgumentError` on invalid input."
  @spec new!(map()) :: t()
  def new!(attrs) do
    case new(attrs) do
      {:ok, trait} -> trait
      {:error, reason} -> raise ArgumentError, "Invalid trait: #{inspect(reason)}"
    end
  end
end
