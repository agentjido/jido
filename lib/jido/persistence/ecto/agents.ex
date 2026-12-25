defmodule Jido.Persistence.Ecto.Agents do
  @moduledoc false
  @behaviour Jido.Persistence.AgentBackend

  alias Jido.Persistence.{Ecto, NamespaceManifest, Record, Store}
  alias Jido.Persistence.Ecto.AgentRow

  @impl true
  def read(config, address, decode_opts) do
    key = Record.agent_key(address)

    case fetch(config, key, decode_opts) do
      {:error, :not_found} ->
        with {:ok, _} <- NamespaceManifest.check(config, address.namespace), do: missing(config, key)

      result ->
        result
    end
  end

  @doc false
  @spec read_raw(Jido.Persistence.Config.t(), binary()) :: {:ok, map()} | {:error, term()}
  def read_raw(config, key) do
    case fetch(config, key, []) do
      {:ok, record, _condition} -> {:ok, record}
      {:error, :not_found} -> missing(config, key)
      error -> error
    end
  end

  # The Mesh already decoded the record on read. Compare the token without
  # requiring retired code or repeating recovery on the write path.
  @spec condition(Jido.Persistence.Config.t(), binary()) :: {:ok, {:token, binary()}} | {:error, term()}
  def condition(config, key) do
    with {:ok, row} <- read_row(config, key), do: {:ok, {:token, row.write_token}}
  end

  defp read_row(%{store: {Ecto, opts}}, key) do
    Store.observed_read(:load, :get, Ecto, fn -> Ecto.read_agent_row(key, opts) end)
  end

  defp fetch(config, key, decode_opts) do
    with {:ok, row} <- read_row(config, key),
         {:ok, record} <- AgentRow.load(row, config, decode_opts) do
      {:ok, record, {:token, row.write_token}}
    end
  end

  # Older direct writes could predate the namespace manifest. Inspect the
  # exact byte key before treating an Address as new, including tombstones.
  defp missing(config, key) do
    with :ok <- no_legacy_record(config, key), do: {:error, :not_found}
  end

  defp no_legacy_record(config, key) do
    case Store.read(config.store, key) do
      {:ok, _bytes, _condition} -> {:error, :legacy_agent_record}
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  @impl true
  def prepare(config, address, :not_found, record) do
    with :ok <- no_legacy_record(config, Record.agent_key(address)), do: AgentRow.dump(record, config)
  end

  def prepare(config, _address, _condition, record), do: AgentRow.dump(record, config)

  @impl true
  def write(%{store: {Ecto, opts}}, address, condition, fields) do
    key = Record.agent_key(address)
    Store.conditional_write(Ecto, fn -> Ecto.write_agent_row(key, condition, fields, opts) end)
  end
end
