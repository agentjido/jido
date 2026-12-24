defmodule Jido.Persistence.ETS.Owner do
  @moduledoc false

  use GenServer

  @spec start_link(term()) :: GenServer.on_start()
  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @spec ensure_table(atom()) :: :ok
  def ensure_table(name) do
    case GenServer.call(__MODULE__, {:ensure_table, name}) do
      :ok -> :ok
      {:error, error} -> raise error
    end
  catch
    :exit, {:noproc, _call} ->
      raise ArgumentError, "add Jido.Persistence.ETS to your supervision tree before using the adapter"
  end

  @impl GenServer
  def init(nil), do: {:ok, nil}

  @impl GenServer
  def handle_call({:ensure_table, name}, _from, state) do
    if :ets.whereis(name) == :undefined do
      :ets.new(name, [:named_table, :public, :ordered_set, read_concurrency: true])
    end

    {:reply, :ok, state}
  rescue
    error in ArgumentError ->
      # A caller can create an explicitly named table outside this adapter.
      result = if :ets.whereis(name) == :undefined, do: {:error, error}, else: :ok
      {:reply, result, state}
  end
end
