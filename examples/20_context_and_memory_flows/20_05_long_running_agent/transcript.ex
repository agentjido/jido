defmodule Jido.Examples.ContextMemory.LongRunning.Transcript do
  @moduledoc "A local, single-writer DETS archive for one conversation."

  def open(name, path, address) do
    with {:ok, table} <- :dets.open_file(name, file: String.to_charlist(path), repair: true) do
      result =
        if :dets.info(table, :size) == 0 do
          with {:ok, true} <- insert_new(table, :address, address), do: :ok
        else
          verify(table, address)
        end

      case result do
        :ok ->
          {:ok, table}

        error ->
          :dets.close(table)
          error
      end
    end
  end

  def verify(table, address) do
    case lookup(table, :address) do
      {:ok, ^address} -> :ok
      {:ok, _} -> {:error, :wrong_conversation}
      {:error, :not_found} -> {:error, :unbound_archive}
      error -> error
    end
  end

  def close(table), do: :dets.close(table)

  def count(table), do: locked(table, fn -> row_count(table) end)

  defp row_count(table) do
    metadata = Enum.count([:address, :pending, :summary], &:dets.member(table, &1))
    :dets.info(table, :size) - metadata
  end

  def read(table, number) when is_integer(number) and number > 0 do
    with {:ok, {_, record}} <- indexed(table, number), do: {:ok, record}
  end

  # A failed/blocked run points directly to the latest completed one.
  # The link and the immutable reply share a single DETS object.
  def recent(table, last, through \\ 0) do
    Stream.unfold(last, fn
      number when number <= through ->
        nil

      number ->
        case completed(table, number) do
          {:ok, 0} -> nil
          {:ok, {_, record}} when record.number <= through -> nil
          {:ok, {previous, record}} -> {record.entries, previous}
          error -> {error, 0}
        end
    end)
  end

  defp completed(table, number) do
    case indexed(table, number) do
      {:ok, {_, %{status: :completed}}} = ok ->
        ok

      {:ok, {0, _}} ->
        {:ok, 0}

      {:ok, {prev, _}} ->
        case indexed(table, prev) do
          {:ok, {_, %{status: :completed}}} = ok -> ok
          _ -> {:error, :invalid_archive}
        end

      error ->
        error
    end
  end

  defp indexed(table, number) do
    case lookup(table, number) do
      {:ok, {prev, %{number: ^number}}} = ok when is_integer(prev) and prev >= 0 and prev < number -> ok
      {:ok, _} -> {:error, :invalid_archive}
      error -> error
    end
  end

  def pending(table), do: lookup(table, :pending)

  def summary(table) do
    case lookup(table, :summary) do
      {:ok, summary} -> summary
      {:error, :not_found} -> %{through: 0, text: nil}
    end
  end

  def reserve(table, %{number: number} = request, expected \\ :any) do
    locked(table, fn ->
      cond do
        :dets.member(table, :pending) ->
          {:error, :already_exists}

        number != row_count(table) + 1 or (expected != :any and summary(table) != expected) ->
          {:error, :stale_revision}

        true ->
          with {:ok, true} <- insert_new(table, :pending, request), do: :ok
      end
    end)
  end

  def append(table, %{number: number, turn_id: id} = turn) do
    locked(table, fn ->
      with {:ok, %{number: ^number, turn_id: ^id}} <- pending(table),
           {:ok, previous} <- previous_completed(table, number - 1) do
        case insert_new(table, number, {previous, turn}) do
          {:ok, true} -> :ok
          {:error, :already_exists} -> check_record(table, number, turn)
          {:error, _reason} = error -> error
        end
      else
        {:ok, _} -> {:error, :conflicting_turn}
        error -> error
      end
    end)
  end

  defp previous_completed(_, 0), do: {:ok, 0}

  defp previous_completed(table, number) do
    case indexed(table, number) do
      {:ok, {_, %{status: :completed}}} -> {:ok, number}
      {:ok, {prev, _}} -> {:ok, prev}
      error -> error
    end
  end

  # Do not hold the archive lock while application code or a model prepares a summary.
  def save_summary(table, previous, count, next) do
    locked(table, fn ->
      cond do
        :dets.member(table, :pending) -> {:error, :pending_turn}
        row_count(table) != count or summary(table) != previous -> {:error, :stale_revision}
        true -> with :ok <- :dets.insert(table, {:summary, next}), do: :dets.sync(table)
      end
    end)
  end

  def clear_pending(table, id) do
    locked(table, fn ->
      with {:ok, %{turn_id: ^id, number: number}} <- pending(table),
           {:ok, %{turn_id: ^id}} <- read(table, number),
           :ok <- :dets.delete(table, :pending) do
        :dets.sync(table)
      else
        {:ok, _} -> {:error, :conflicting_turn}
        error -> error
      end
    end)
  end

  defp locked(table, fun), do: :global.trans({{__MODULE__, table}, self()}, fun, [node()])

  defp insert_new(table, key, value) do
    case :dets.insert_new(table, {key, value}) do
      true ->
        with :ok <- :dets.sync(table), do: {:ok, true}

      false ->
        {:error, :already_exists}

      {:error, _reason} = error ->
        error
    end
  end

  defp check_record(table, number, turn) do
    case read(table, number) do
      {:ok, ^turn} -> :dets.sync(table)
      {:ok, _other} -> {:error, :conflicting_turn}
      {:error, _reason} = error -> error
    end
  end

  defp lookup(table, key) do
    case :dets.lookup(table, key) do
      [{^key, value}] -> {:ok, value}
      [] -> {:error, :not_found}
      {:error, _reason} = error -> error
    end
  end
end
