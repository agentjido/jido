defmodule Jido.Character.Schema.Memory do
  @moduledoc "Character memory with entries and capacity limit."

  alias Jido.Character.Schema.MemoryEntry

  alias Jido.Joi

  @schema Zoi.struct(
            __MODULE__,
            %{
              entries: Zoi.array(MemoryEntry.schema()) |> Zoi.default([]),
              capacity: Zoi.integer() |> Zoi.positive() |> Zoi.default(100)
            },
            coerce: true
          )

  @type t :: unquote(Joi.type_spec(@schema))

  @enforce_keys Joi.enforce_keys(@schema)
  defstruct Joi.struct_fields(@schema)

  @doc "Returns the Zoi schema for Memory"
  @spec schema() :: Zoi.schema()
  def schema, do: @schema

  @doc "Builds a `Memory` struct from `attrs`, applying defaults and validating with `schema/0`."
  @spec new(map()) :: {:ok, t()} | {:error, term()}
  def new(attrs \\ %{}), do: Joi.parse(@schema, attrs)

  @doc "Same as `new/1`, but returns the struct and raises `ArgumentError` on invalid input."
  @spec new!(map()) :: t()
  def new!(attrs \\ %{}) do
    case new(attrs) do
      {:ok, memory} -> memory
      {:error, reason} -> raise ArgumentError, "Invalid memory: #{inspect(reason)}"
    end
  end
end
