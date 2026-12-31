defmodule Jido.Character.Persistence.Memory do
  @moduledoc """
  Simple in-memory persistence adapter for characters.

  Uses ETS for storage, keyed by `{module, id}` to support
  multiple character types with the same id.

  A dedicated process starts on first use and owns the ETS table. Characters
  survive the exit of the first caller. If the owner exits, ETS deletes the
  data and the next call creates an empty table.
  Use for development, testing, or short-lived sessions.
  """

  @behaviour Jido.Character.Persistence.Adapter

  alias __MODULE__.TableOwner
  alias Jido.Character.Definition

  @table __MODULE__

  # Matching `__struct__` instead of `%Definition{}` avoids an export dependency
  # on Definition, which names this module as its default adapter at compile time.

  @impl true
  def save(%{__struct__: Definition} = defn, %{id: id} = char) when is_binary(id) do
    ensure_table()
    true = :ets.insert(@table, {{defn.module, id}, char})
    {:ok, char}
  end

  def save(%{__struct__: Definition} = defn, %{"id" => id} = char) do
    save(defn, Map.put(char, :id, id))
  end

  @impl true
  def get(%{__struct__: Definition} = defn, id) when is_binary(id) do
    ensure_table()

    case :ets.lookup(@table, {defn.module, id}) do
      [{_key, char}] -> {:ok, char}
      [] -> {:error, :not_found}
    end
  end

  @impl true
  def delete(%{__struct__: Definition} = defn, id) when is_binary(id) do
    ensure_table()
    :ets.delete(@table, {defn.module, id})
    :ok
  end

  @doc "Clear all characters from memory. Useful for testing."
  @spec clear_all() :: :ok
  def clear_all do
    ensure_table()
    :ets.delete_all_objects(@table)
    :ok
  end

  # Only creation and handover from an older adapter need serialization.
  # Once the owner has created the table, callers can use ETS directly.
  defp ensure_table do
    if :ets.info(@table, :owner) != Process.whereis(TableOwner) do
      ensure_owner()
    end
  end

  defp ensure_owner do
    case TableOwner.start() do
      {:ok, _pid} -> TableOwner.ensure_table(@table)
      {:error, {:already_started, _pid}} -> TableOwner.ensure_table(@table)
    end
  catch
    # The owner died between starting and the call. Start it again once
    # (another caller may beat us to it) and let it recreate the table.
    :exit, _reason ->
      _ = TableOwner.start()
      TableOwner.ensure_table(@table)
  end

  defmodule TableOwner do
    @moduledoc false

    use GenServer

    @spec start() :: GenServer.on_start()
    def start do
      GenServer.start(__MODULE__, :ok, name: __MODULE__)
    end

    @spec ensure_table(atom()) :: :ok
    def ensure_table(table) do
      GenServer.call(__MODULE__, {:ensure_table, table})
    end

    @impl true
    def init(:ok) do
      {:ok, %{table: nil, monitored: nil}}
    end

    @impl true
    def handle_call({:ensure_table, table}, _from, state) do
      {:reply, :ok, ensure(state, table)}
    end

    @impl true
    def handle_info({:DOWN, _ref, :process, pid, _reason}, %{monitored: pid} = state) do
      # A table created before this owner existed belonged to a process
      # that has now exited, so ETS has deleted it. Recreate it here,
      # where it will be owned by this long-lived process.
      {:noreply, ensure(%{state | monitored: nil}, state.table)}
    end

    def handle_info(_message, state) do
      {:noreply, state}
    end

    # Check existence and ownership together. A legacy owner can exit
    # between two separate ETS lookups.
    defp ensure(state, table) do
      case :ets.info(table, :owner) do
        :undefined ->
          :ets.new(table, [:named_table, :set, :public, read_concurrency: true])
          %{state | table: table, monitored: nil}

        owner when owner == self() or owner == state.monitored ->
          state

        owner ->
          Process.monitor(owner)
          %{state | table: table, monitored: owner}
      end
    end
  end
end
