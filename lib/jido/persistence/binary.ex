defmodule Jido.Persistence.Binary do
  @moduledoc false
  @behaviour Jido.Persistence.AgentBackend

  alias Jido.Instance.Mesh.Gateway
  alias Jido.Persistence.{Record, Store}

  @impl true
  def read(config, address, opts) do
    with {:ok, bytes, condition} <- Store.read(read_store(config.store, opts), Record.agent_key(address)),
         {:ok, record} <- Record.decode(bytes, config, opts) do
      {:ok, record, condition}
    end
  end

  # An SQL Mesh authority must decode the old row before returning its bytes.
  # Forward only the explicit upgrade list, never general decoder options.
  defp read_store({Gateway, [authority: pid]}, legacy_modules: [_ | _] = modules),
    do: {Gateway, authority: pid, legacy_modules: modules}

  defp read_store(store, _opts), do: store

  @impl true
  def prepare(config, _address, _condition, record), do: Record.encode(record, config)

  @impl true
  def write(config, address, condition, bytes) do
    Store.compare_and_swap(config.store, Record.agent_key(address), condition, bytes)
  end
end
