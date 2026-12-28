defmodule Jido.Test.Persistence.BedrockRepo do
  @moduledoc false
  # An in-memory stand-in for a `Bedrock.Repo` module. Transactions are
  # serialized, buffer their writes and commit them only when the function
  # returns `:ok` or `{:ok, result}`, as Bedrock's serializable transactions do.
  use Agent

  @table __MODULE__
  @buffer {__MODULE__, :writes}

  def start_link(_opts), do: Agent.start_link(fn -> :ets.new(@table, [:ordered_set, :public, :named_table]) end)

  def transact(fun) do
    :global.trans({{__MODULE__, :tx}, self()}, fn -> run(fun) end, [node()])
  end

  defp run(fun) do
    Process.put(@buffer, %{})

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
    Enum.each(Process.get(@buffer), fn
      {key, nil} -> :ets.delete(@table, key)
      pair -> :ets.insert(@table, pair)
    end)
  end

  def rollback(reason), do: throw({__MODULE__, :rollback, reason})

  def get(key), do: Map.get_lazy(Process.get(@buffer, %{}), key, fn -> :ets.lookup_element(@table, key, 2, nil) end)
  def clear(key), do: put(key, nil)

  def put(key, value) do
    Process.put(@buffer, Map.put(Process.get(@buffer), key, value))
    :ok
  end

  def get_range({first, last}, opts \\ []) do
    spec = [{{:"$1", :"$2"}, [{:>=, :"$1", first}, {:<, :"$1", last}], [{{:"$1", :"$2"}}]}]
    entries = :ets.select(@table, spec)
    if limit = opts[:limit], do: Enum.take(entries, limit), else: entries
  end
end
