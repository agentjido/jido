defmodule Jido.Test.Persistence.BedrockRepo do
  @moduledoc false
  # An in-memory stand-in for a `Bedrock.Repo` module. Transactions are
  # serialized, buffer their writes and commit them only when the function
  # returns `:ok` or `{:ok, result}`, as Bedrock's serializable transactions do.

  @table __MODULE__
  @buffer {__MODULE__, :writes}

  def child_spec(_) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, []}}
  end

  def start_link do
    parent = self()

    pid =
      spawn_link(fn ->
        :ets.new(@table, [:ordered_set, :public, :named_table])
        send(parent, {__MODULE__, :ready})
        Process.sleep(:infinity)
      end)

    receive do
      {__MODULE__, :ready} -> {:ok, pid}
    end
  end

  def transact(fun) do
    :global.trans({{__MODULE__, :tx}, self()}, fn -> run(fun) end, [node()])
  end

  defp run(fun) do
    Process.put(@buffer, [])

    try do
      result = fun.()
      if result == :ok or match?({:ok, _}, result), do: commit()
      result
    catch
      :throw, {__MODULE__, :rollback, reason} -> {:error, reason}
    after
      Process.delete(@buffer)
    end
  end

  defp commit do
    for write <- Enum.reverse(Process.get(@buffer)) do
      case write do
        {:put, key, value} -> :ets.insert(@table, {key, value})
        {:clear, key} -> :ets.delete(@table, key)
      end
    end
  end

  def rollback(reason), do: throw({__MODULE__, :rollback, reason})

  def get(key) do
    case Enum.find(Process.get(@buffer, []), &(elem(&1, 1) == key)) do
      {:put, ^key, value} -> value
      {:clear, ^key} -> nil
      nil -> stored(key)
    end
  end

  defp stored(key) do
    case :ets.lookup(@table, key) do
      [{^key, value}] -> value
      [] -> nil
    end
  end

  def put(key, value), do: buffer({:put, key, value})
  def clear(key), do: buffer({:clear, key})

  defp buffer(write) do
    Process.put(@buffer, [write | Process.get(@buffer)])
    :ok
  end

  def get_range({first, last}, opts \\ []) do
    spec = [{{:"$1", :"$2"}, [{:>=, :"$1", first}, {:<, :"$1", last}], [{{:"$1", :"$2"}}]}]
    entries = :ets.select(@table, spec)
    if limit = opts[:limit], do: Enum.take(entries, limit), else: entries
  end
end
