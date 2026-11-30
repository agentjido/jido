defmodule Jido.Test.Codec.Fixtures.Address do
  @moduledoc false

  @schema Zoi.struct(
            __MODULE__,
            %{
              street: Zoi.string(),
              postal_code: Zoi.string()
            },
            unrecognized_keys: :error
          )

  use Jido.Codec, schema: @schema
  codec(:postal_code, as: "postalCode")

  @enforce_keys Zoi.Struct.enforce_keys(@schema)
  defstruct Zoi.Struct.struct_fields(@schema)

  def schema, do: @schema
end

defmodule Jido.Test.Codec.Fixtures.Person do
  @moduledoc false

  alias Jido.Test.Codec.Fixtures.Address

  @schema Zoi.struct(
            __MODULE__,
            %{
              name: Zoi.string(),
              address: Address.schema(),
              state: Zoi.enum([:active, :disabled]),
              nickname: Zoi.string() |> Zoi.nullable() |> Zoi.default(nil),
              tag: Zoi.string()
            },
            unrecognized_keys: :error
          )

  use Jido.Codec, schema: @schema
  codec(:name, decode: :normalize_name, encode: :lower_name)
  codec(:nickname, omit: nil)

  @enforce_keys Zoi.Struct.enforce_keys(@schema)
  defstruct Zoi.Struct.struct_fields(@schema)

  def schema, do: @schema
  def normalize_name(value), do: String.trim(value)
  def lower_name(value), do: String.downcase(value)
end

defmodule Jido.Test.Codec.Fixtures.NamedMap do
  @moduledoc false

  @schema Zoi.map(
            %{
              state: Zoi.enum([:ready, :stopped]),
              count: Zoi.integer()
            },
            unrecognized_keys: :error
          )

  use Jido.Codec, schema: @schema
end
