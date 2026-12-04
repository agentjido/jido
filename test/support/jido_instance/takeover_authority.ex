defmodule Jido.Test.Instance.TakeoverAuthority do
  @moduledoc false

  # This fixture runs only on the standby. The home has no Mnesia copy.
  use GenServer

  def start(table, home) do
    GenServer.start(__MODULE__, {table, home})
  end

  def grant(table) do
    transaction(fn ->
      [{^table, :grant, grant}] = :mnesia.read(table, :grant)
      grant
    end)
  end

  def read(table) do
    transaction(fn ->
      [{^table, :turn, turn}] = :mnesia.read(table, :turn)
      turn
    end)
  end

  def admit(table, grant) do
    transaction(fn -> check_grant(table, grant, :read) end)
  end

  def commit(table, grant, expected, next) do
    transaction(fn ->
      with :ok <- check_grant(table, grant, :write) do
        case {:mnesia.read(table, :turn, :write), expected} do
          {[], :not_found} -> :mnesia.write({table, :turn, next})
          {[{^table, :turn, ^expected}], _} -> :mnesia.write({table, :turn, next})
          _other -> {:error, :conflict}
        end
      end
    end)
  end

  @impl true
  def init({table, home}) do
    home_grant = {home, make_ref(), 1}

    :ok =
      transaction(fn ->
        [] = :mnesia.read(table, :grant, :write)
        :mnesia.write({table, :grant, home_grant})
      end)

    true = Node.monitor(home, true)
    {:ok, {table, home_grant}}
  end

  @impl true
  def handle_info({:nodedown, home}, {table, {home, _, epoch} = home_grant} = state) do
    next_grant = {node(), make_ref(), epoch + 1}

    transaction(fn ->
      with :ok <- check_grant(table, home_grant, :write) do
        :mnesia.write({table, :grant, next_grant})
      end
    end)

    {:noreply, state}
  end

  defp check_grant(table, grant, lock) do
    case :mnesia.read(table, :grant, lock) do
      [{^table, :grant, ^grant}] -> :ok
      _other -> {:error, {:rejected, :stale_grant}}
    end
  end

  defp transaction(fun) do
    case :mnesia.sync_transaction(fun) do
      {:atomic, result} -> result
      {:aborted, reason} -> {:error, reason}
    end
  end
end
