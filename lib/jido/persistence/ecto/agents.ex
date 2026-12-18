defmodule Jido.Persistence.Ecto.Agents do
  @moduledoc false
  @behaviour Jido.Persistence.AgentBackend

  alias Jido.Persistence.{Ecto, Record, Store}
  alias Jido.Persistence.Ecto.AgentRow

  @impl true
  def read(config, address, decode_opts) do
    fetch(config, Record.agent_key(address), decode_opts)
  end

  @doc false
  def read_raw(config, key) do
    with {:ok, record, _condition} <- fetch(config, key, []), do: {:ok, record}
  end

  defp fetch(%{store: {Ecto, opts}} = config, key, decode_opts) do
    read = fn -> Ecto.read_agent_row(key, opts) end

    with {:ok, row} <- Store.observed_read(:load, :get, Ecto, read),
         {:ok, record} <- AgentRow.load(row, config, decode_opts) do
      {:ok, record, {:token, row.write_token}}
    end
  end

  @impl true
  def prepare(config, record), do: AgentRow.dump(record, config)

  @impl true
  def write(%{store: {Ecto, opts}}, address, condition, fields) do
    key = Record.agent_key(address)
    Store.conditional_write(Ecto, fn -> Ecto.write_agent_row(key, condition, fields, opts) end)
  end
end
