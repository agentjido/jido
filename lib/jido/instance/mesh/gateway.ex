defmodule Jido.Instance.Mesh.Gateway do
  @moduledoc false
  @behaviour Jido.Persistence.Store
  alias Jido.Instance.Mesh
  alias Jido.Persistence.{AgentBackend, ContinuationStore, Ecto, Record, Store}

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
  def execute(s, _node, "jido:namespace:v3:" <> _ = key, :read), do: read(s, key, 0)
  def execute(s, _node, "jido:wake:v3:" <> _ = key, :read), do: read(s, key, 0)

  def execute(s, host, key, op) do
    # A draining owner may compare its waiting checkpoint, but may no longer write.
    with {:ok, address} <- address(s, key),
         {:ok, ^host, epoch} <- Mesh.grant(s, address, op) do
      perform(s, key, op, epoch)
    else
      _ -> denied(op)
    end
  end

  defp denied(:read), do: {:error, :cluster_not_home}
  defp denied(_), do: {:error, {:rejected, :cluster_not_home}}

  defp address(_, "jido:execution:v3:" <> suffix), do: ContinuationStore.execution_address(suffix)
  defp address(s, key), do: Map.fetch(s.keys, key)

  defp perform(s, key, :read, epoch), do: read(s, key, epoch)

  defp perform(%{config: %{store: {Ecto, _}}}, "jido:agent:v3:" <> _, :delete, _),
    do: {:error, {:rejected, :agent_tombstone_required}}

  defp perform(s, key, :delete, _), do: Store.delete(s.config.store, key)
  defp perform(s, key, {:swap, :not_found, value}, _), do: swap(s, key, :not_found, value)

  defp perform(s, key, {:swap, expected, value}, epoch) do
    with {:ok, _, condition} <- fetch(s, key),
         true <- expected == {:token, token(key, epoch, condition)} do
      swap(s, key, condition, value)
    else
      false -> {:error, :conflict}
      {:error, :not_found} -> {:error, :conflict}
      error -> error
    end
  end

  defp read(s, key, epoch) do
    with {:ok, value, condition} <- fetch(s, key) do
      {:ok, value, token(key, epoch, condition)}
    end
  end

  # Mesh peers exchange bytes. Only the authority knows the SQL repo and
  # converts the wire record while keeping the row's CAS condition.
  defp fetch(%{config: %{store: {Ecto, _}} = config} = s, "jido:agent:v3:" <> _ = key) do
    with {:ok, record, condition} <- AgentBackend.read(config, Map.fetch!(s.keys, key)),
         {:ok, bytes} <- Record.encode(record, config) do
      {:ok, bytes, condition}
    end
  end

  defp fetch(s, key), do: Store.read(s.config.store, key)

  defp swap(%{config: %{store: {Ecto, _}} = config} = s, "jido:agent:v3:" <> _ = key, condition, value) do
    address = Map.fetch!(s.keys, key)

    with {:ok, %{agent_module: module} = record} <- Record.decode(value, config),
         :ok <- Record.validate(record, address, module) do
      AgentBackend.write(config, address, :pinned, condition, record)
    else
      _ -> {:error, {:rejected, :invalid_persistence_record}}
    end
  end

  defp swap(s, key, condition, value), do: Store.compare_and_swap(s.config.store, key, condition, value)

  defp token(key, epoch, condition), do: :crypto.hash(:sha256, :erlang.term_to_binary({self(), key, epoch, condition}))
end
