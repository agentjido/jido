defmodule Jido.Persistence.NamespaceManifest do
  @moduledoc false

  alias Jido.Persistence.{Codec, Config, Ecto, Store}

  @format 1
  @key_prefix "jido:namespace:v3:"
  @wake_bucket_ms 60_000
  @wake_shards 64

  @spec open(Config.t() | nil, String.t() | nil) :: :ok | {:error, term()}
  def open(nil, _namespace), do: :ok

  def open(%Config{}, namespace) when not is_binary(namespace),
    do: {:error, :stable_namespace_required}

  def open(%Config{} = config, namespace) do
    with {:ok, status} <- check(config, namespace) do
      open_manifest(config, namespace, status)
    end
  end

  defp open_manifest(config, _namespace, :pinned), do: check_tables(config)
  defp open_manifest(config, namespace, :missing), do: confirm(config, namespace, :missing)

  # Detect an incomplete migration before claiming an empty namespace.
  defp check_tables(%Config{execution_layout: :native, store: {Ecto, opts}}),
    do: Ecto.execution(opts, nil, :read, :check_tables)

  defp check_tables(_), do: :ok

  @spec check(Config.t(), String.t()) :: {:ok, :pinned | :missing} | {:error, term()}
  def check(%Config{} = config, namespace) do
    case read(config, namespace) do
      {:ok, actual} ->
        expected = expected_manifest(config, namespace, actual)

        if actual === expected,
          do: {:ok, :pinned},
          else: {:error, {:persistence_namespace_mismatch, expected, actual}}

      {:error, :not_found} ->
        {:ok, :missing}

      {:error, _reason} = error ->
        error
    end
  end

  @spec confirm(Config.t(), String.t(), :pinned | :missing) :: :ok | {:error, term()}
  def confirm(_config, _namespace, :pinned), do: :ok

  def confirm(%Config{} = config, namespace, :missing) do
    with :ok <- check_tables(config),
         {:ok, bytes} <- Codec.JSON.encode(build(config, namespace)) do
      case Store.compare_and_swap(config.store, key(namespace), :not_found, bytes) do
        :ok -> :ok
        {:error, :conflict} -> confirm_after_conflict(config, namespace)
        {:error, _reason} = error -> error
      end
    end
  end

  @spec read(Config.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def read(%Config{} = config, namespace) when is_binary(namespace) do
    with {:ok, bytes, _condition} <- Store.read(config.store, key(namespace)) do
      decode(bytes)
    end
  end

  defp confirm_after_conflict(config, namespace) do
    case check(config, namespace) do
      {:ok, :pinned} -> :ok
      {:ok, :missing} -> {:error, :conflict}
      {:error, _reason} = error -> error
    end
  end

  defp decode(bytes) do
    case Codec.JSON.decode(bytes, []) do
      {:ok, %{format: @format} = manifest} -> {:ok, manifest}
      _other -> {:error, :invalid_persistence_namespace_manifest}
    end
  end

  # The Mesh authority checks the physical format before admitting peers.
  # A peer sees the same pinned manifest through the binary gateway.
  defp expected_manifest(%Config{store: {Jido.Instance.Mesh.Gateway, _}} = config, namespace, %{
         records: %{agent: "sql-v1"}
       }) do
    put_in(build(config, namespace), [:records, :agent], "sql-v1")
  end

  defp expected_manifest(config, namespace, _actual), do: build(config, namespace)

  defp build(%Config{codec: codec, store: {adapter, _opts}, execution_layout: layout}, namespace) do
    %{
      format: @format,
      namespace: namespace,
      codec: %{id: codec.id(), version: codec.version()},
      records: %{agent: agent_format(adapter), execution: if(layout == :native, do: "sql-v1", else: 3), wake: 3},
      wake: %{bucket_ms: @wake_bucket_ms, shards: @wake_shards}
    }
  end

  defp agent_format(Jido.Persistence.Ecto), do: "sql-v1"
  defp agent_format(_adapter), do: 3

  defp key(namespace), do: @key_prefix <> Base.url_encode64(namespace, padding: false)
end
