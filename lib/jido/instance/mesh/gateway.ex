defmodule Jido.Instance.Mesh.Gateway do
  @moduledoc false
  @behaviour Jido.Persistence.Store
  alias Jido.Instance.Mesh
  alias Jido.Persistence.{ContinuationStore, Store}

  @impl true
  def validate_options(authority: pid) when is_pid(pid), do: :ok
  def validate_options(_), do: {:error, :invalid_authority}

  @impl true
  def get(key, opts), do: request(opts, key, :read)

  @impl true
  def compare_and_swap(key, condition, value, opts), do: request(opts, key, {:swap, condition, value})

  @impl true
  def delete(key, opts), do: request(opts, key, :delete)

  defp request([authority: pid], key, op), do: Mesh.request(pid, {:store, key, op})

  # Called only by the authority. Never give peers the underlying store options.
  def execute(s, _node, "jido:namespace:v3:" <> _ = key, :read), do: read(s.store, key, 0)
  def execute(s, _node, "jido:wake:v3:" <> _ = key, :read), do: read(s.store, key, 0)

  def execute(s, host, key, op) do
    # A draining owner may compare its waiting checkpoint, but may no longer write.
    with {:ok, address} <- address(s, key),
         {:ok, ^host, epoch} <- Mesh.grant(s, address, op) do
      perform(s.store, key, op, epoch)
    else
      _ -> denied(op)
    end
  end

  defp denied(:read), do: {:error, :cluster_not_home}
  defp denied(_), do: {:error, {:rejected, :cluster_not_home}}

  defp address(_, "jido:execution:v3:" <> suffix), do: ContinuationStore.execution_address(suffix)
  defp address(s, key), do: Map.fetch(s.keys, key)

  defp perform(store, key, :read, epoch), do: read(store, key, epoch)
  defp perform(store, key, :delete, _), do: Store.delete(store, key)
  defp perform(store, key, {:swap, :not_found, value}, _), do: Store.compare_and_swap(store, key, :not_found, value)

  defp perform(store, key, {:swap, expected, value}, epoch) do
    with {:ok, _, condition} <- Store.read(store, key),
         true <- expected == {:token, token(key, epoch, condition)} do
      Store.compare_and_swap(store, key, condition, value)
    else
      false -> {:error, :conflict}
      {:error, :not_found} -> {:error, :conflict}
      error -> error
    end
  end

  defp read(store, key, epoch) do
    with {:ok, value, condition} <- Store.read(store, key) do
      {:ok, value, token(key, epoch, condition)}
    end
  end

  defp token(key, epoch, condition), do: :crypto.hash(:sha256, :erlang.term_to_binary({self(), key, epoch, condition}))
end
