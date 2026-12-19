defmodule Jido.Persistence.Config do
  @moduledoc """
  One validated persistence profile for a Jido instance.

  A profile combines one Store with one codec. Ecto uses SQL rows for
  Agents and applies the codec to their recovery data. Adapter declarations are
  shorthand for the default `Jido.Persistence.Codec.Term` codec. Use a unique
  keyword profile to select another codec:

      [store: {Jido.Persistence.File, path: "data/jido"},
       codec: Jido.Persistence.Codec.JSON]

  With the Term codec, set `:execution_compression` to `true` to compress
  prepared execution records, fact values, and event batches. It defaults to
  `false`. Both settings read compressed and uncompressed Term records.

  For the Ecto store, set `:direct_execution_layout` to `:packed` to try
  one immutable record per checkpoint for new direct Durable executions.
  Each packed checkpoint is limited to 1 MiB. Existing direct executions
  keep their stored layout when the setting changes.

  To use version 3 SQL tables for both standalone executions and Agent
  Flow Turns, select `execution_layout: :native` on a fresh Ecto namespace.
  The namespace pins this choice. Omit `:direct_execution_layout` in this mode.
  """

  alias Jido.Persistence.Codec
  alias Jido.Persistence.Codec.Term
  alias Jido.Persistence.Store

  @enforce_keys [:store, :codec]
  defstruct [
    :store,
    :codec,
    execution_compression: false,
    execution_layout: :binary,
    direct_execution_layout: :separate
  ]

  @type t :: %__MODULE__{
          store: Store.config(),
          codec: module(),
          execution_compression: boolean(),
          execution_layout: :binary | :native,
          direct_execution_layout: :separate | :packed
        }
  @profile_keys [:store, :codec, :execution_compression, :execution_layout, :direct_execution_layout]

  @doc """
  Opens the Store and validates the codec and compression options.

  Accepts a Store declaration, a profile keyword list, or an existing config.
  Pass `nil` or `false` to return `{:ok, nil}` for an instance without
  persistence. An invalid declaration returns `{:error, reason}`.
  """
  @spec open(term()) :: {:ok, t() | nil} | {:error, term()}
  def open(nil), do: {:ok, nil}
  def open(false), do: {:ok, nil}
  def open(%__MODULE__{} = config), do: validate(config)

  def open(declaration) when is_list(declaration) do
    if Keyword.keyword?(declaration) and
         Enum.any?(@profile_keys, &Keyword.has_key?(declaration, &1)) do
      with :ok <- validate_profile_keys(declaration) do
        validate(%__MODULE__{
          store: Keyword.fetch!(declaration, :store),
          codec: Keyword.get(declaration, :codec, Term),
          execution_compression: Keyword.get(declaration, :execution_compression, false),
          execution_layout: Keyword.get(declaration, :execution_layout, :binary),
          direct_execution_layout: Keyword.get(declaration, :direct_execution_layout, :separate)
        })
      end
    else
      {:error, {:invalid_persistence_profile, declaration}}
    end
  end

  def open(declaration), do: validate(%__MODULE__{store: declaration, codec: Term})

  @doc "Opens a profile like `open/1` and raises `ArgumentError` on error."
  @spec normalize(term()) :: t() | nil
  def normalize(declaration) do
    case open(declaration) do
      {:ok, config} -> config
      {:error, reason} -> raise ArgumentError, "invalid Jido persistence profile: #{inspect(reason)}"
    end
  end

  @doc "Encodes a value with the profile's codec."
  @spec encode(t(), term()) :: {:ok, binary()} | {:error, term()}
  def encode(%__MODULE__{codec: codec}, value), do: codec.encode(value)

  @doc "Decodes stored bytes with the profile's codec and the supplied codec options."
  @spec decode(t(), binary(), keyword()) :: {:ok, term()} | {:error, term()}
  def decode(%__MODULE__{codec: codec}, bytes, opts \\ []), do: codec.decode(bytes, opts)

  defp validate(%__MODULE__{} = config) do
    with {:ok, store} <- Store.open(config.store),
         {:ok, codec} <- Codec.open(config.codec),
         :ok <- validate_compression(config.execution_compression, codec),
         :ok <- validate_execution(config.execution_layout, config.direct_execution_layout, store) do
      {:ok, %{config | store: store, codec: codec}}
    end
  end

  defp validate_compression(false, _codec), do: :ok
  defp validate_compression(true, Term), do: :ok
  defp validate_compression(true, codec), do: {:error, {:execution_compression_requires_term_codec, codec}}
  defp validate_compression(value, _codec), do: {:error, {:invalid_execution_compression, value}}

  defp validate_execution(:binary, layout, store), do: validate_layout(layout, store)

  defp validate_execution(:native, :separate, {adapter, _})
       when adapter in [Jido.Persistence.Ecto, Jido.Instance.Mesh.Gateway], do: :ok

  defp validate_execution(:native, :separate, {adapter, _}), do: {:error, {:native_execution_requires_ecto, adapter}}
  defp validate_execution(:native, layout, _), do: {:error, {:incompatible_execution_layout, layout}}
  defp validate_execution(layout, _, _), do: {:error, {:invalid_execution_layout, layout}}

  defp validate_layout(:separate, _store), do: :ok
  defp validate_layout(:packed, {Jido.Persistence.Ecto, _opts}), do: :ok

  defp validate_layout(:packed, {adapter, _opts}), do: {:error, {:packed_execution_requires_ecto, adapter}}
  defp validate_layout(layout, _store), do: {:error, {:invalid_direct_execution_layout, layout}}

  defp validate_profile_keys(opts) do
    keys = Keyword.keys(opts)
    unknown = keys |> Enum.reject(&(&1 in @profile_keys)) |> Enum.uniq()
    duplicates = keys -- Enum.uniq(keys)

    cond do
      unknown != [] -> {:error, {:unknown_persistence_profile_options, unknown}}
      duplicates != [] -> {:error, {:duplicate_persistence_profile_options, Enum.uniq(duplicates)}}
      not Keyword.has_key?(opts, :store) -> {:error, {:missing_persistence_profile_option, :store}}
      true -> :ok
    end
  end
end
