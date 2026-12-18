defmodule Jido.Persistence.Binary do
  @moduledoc false
  @behaviour Jido.Persistence.AgentBackend

  alias Jido.Persistence.{Record, Store}

  @impl true
  def read(config, address, opts) do
    with {:ok, bytes, condition} <- Store.read(config.store, Record.agent_key(address)),
         {:ok, record} <- Record.decode(bytes, config, opts) do
      {:ok, record, condition}
    end
  end

  @impl true
  def prepare(config, record), do: Record.encode(record, config)

  @impl true
  def write(config, address, condition, bytes) do
    Store.compare_and_swap(config.store, Record.agent_key(address), condition, bytes)
  end
end
