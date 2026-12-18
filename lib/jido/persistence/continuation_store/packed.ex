defmodule Jido.Persistence.ContinuationStore.Packed do
  @moduledoc false
  @behaviour Jido.Persistence.Store

  alias Jido.Persistence.Codec.Term
  alias Jido.Persistence.{Config, Ecto, Store}

  @magic "JIDO_PACKED_EXEC"
  @max_bytes 1_048_576

  def profile(%Config{} = profile, key) do
    %{profile | store: {__MODULE__, [store: profile.store, key: key]}, direct_execution_layout: :separate}
  end

  def packed?(%Config{store: {__MODULE__, _opts}}), do: true
  def packed?(%Config{}), do: false

  def packed_record?(<<@magic, _::binary>>), do: true
  def packed_record?(_bytes), do: false

  def snapshot(%Config{store: {__MODULE__, opts}} = profile) do
    case Keyword.fetch(opts, :snapshot) do
      {:ok, _records} -> {:ok, profile}
      :error -> read_snapshot(profile, opts)
    end
  end

  def snapshot(%Config{} = profile), do: {:ok, profile}

  def view(%Config{} = profile) do
    case snapshot(profile) do
      {:error, :not_found} ->
        {__MODULE__, opts} = profile.store
        {:ok, with_records(profile, opts, %{})}

      result ->
        result
    end
  end

  def transaction(%Config{store: {__MODULE__, opts}}, work), do: transact(opts, work)
  def transaction(%Config{}, work), do: work.()

  # The tool has returned. Only its receipt write can run more than once.
  def receipt(%Config{store: {__MODULE__, opts}}, work), do: transact(opts, work, :receipt)
  def receipt(%Config{}, work), do: work.()

  # Only a Runic Worker uses this entry point. Its cursor dies with the
  # Worker. A new owner always reconstructs the committed view from Ecto.
  def checkpoint(%Config{store: {__MODULE__, opts}}, work) do
    key = transaction_key(opts)

    initial =
      case Process.get({__MODULE__, :cursor}) do
        {^key, records, ordinal} -> {records, ordinal}
        _ -> {%{}, 0}
      end

    update_record(opts, key, work, initial, :worker)
  end

  def checkpoint(%Config{}, work), do: work.()

  # Runic saves facts and appends the matching events in the same worker.
  # Stage only those facts. Runic retains the original events on write failure.
  def stage_fact(id, hash, value) do
    key = {__MODULE__, :facts, id}
    Process.put(key, [{hash, value} | Process.get(key, [])])
    :ok
  end

  def take_facts(id), do: Enum.reverse(Process.delete({__MODULE__, :facts, id}) || [])

  @impl true
  def validate_options(opts) do
    with {:ok, {_adapter, _opts}} <- Store.open(Keyword.fetch!(opts, :store)), do: :ok
  end

  @impl true
  def get(key, opts) do
    with {:ok, records} <- records(opts) do
      case Map.fetch(records, key) do
        {:ok, bytes} -> {:ok, bytes}
        :error -> {:error, :not_found}
      end
    end
  end

  @impl true
  def compare_and_swap(key, expected, value, opts) do
    transact(opts, fn ->
      record_key = transaction_key(opts)
      {records, touched} = Process.get(record_key)

      if Map.get(records, key, :not_found) == expected do
        Process.put(record_key, {Map.put(records, key, value), MapSet.put(touched, key)})
        :ok
      else
        {:error, :conflict}
      end
    end)
  end

  # The operation owner checked the terminal state against the whole row
  # sequence. Delete that sequence in one statement, including its first key.
  def delete_execution(opts) do
    {Ecto, ecto_opts} = opts[:store]
    Ecto.delete_checkpoints(opts[:key], ecto_opts)
  end

  @impl true
  def delete(key, opts) do
    transact(opts, fn ->
      record_key = transaction_key(opts)
      {records, touched} = Process.get(record_key)
      Process.put(record_key, {Map.delete(records, key), MapSet.put(touched, key)})
      :ok
    end)
  end

  defp read_snapshot(profile, opts) do
    with {:ok, records, next_ordinal} <- read_checkpoints(opts),
         true <- next_ordinal > 0 do
      {:ok, with_records(profile, opts, records)}
    else
      false -> {:error, :not_found}
      error -> error
    end
  end

  defp with_records(profile, opts, records),
    do: %{profile | store: {__MODULE__, Keyword.put(opts, :snapshot, records)}}

  defp records(opts) do
    case Process.get(transaction_key(opts)) || Keyword.get(opts, :snapshot) do
      {records, _touched} ->
        {:ok, records}

      nil ->
        with {:ok, records, _next_ordinal} <- read_checkpoints(opts), do: {:ok, records}

      records ->
        {:ok, records}
    end
  end

  defp transact(opts, work, scope \\ :once) do
    key = transaction_key(opts)

    cond do
      Keyword.has_key?(opts, :snapshot) -> {:error, {:rejected, :packed_snapshot_read_only}}
      Process.get(key) -> work.()
      true -> update_record(opts, key, work, {%{}, 0}, scope)
    end
  end

  defp update_record(opts, key, work, initial, scope) do
    # Other writers, such as tool receipt saves, may have published a suffix.
    with {:ok, original, ordinal} <- read_checkpoints(opts, initial) do
      publish(opts, key, work, original, ordinal, scope)
    end
  end

  defp publish(opts, key, work, original, ordinal, scope) do
    with {:ok, result, records, touched} <- stage(key, original, work) do
      case commit(opts, ordinal, original, records, touched) do
        {:ok, next} ->
          remember_cursor(scope, key, records, next)
          result

        {:error, :conflict} when scope == :receipt ->
          retry_receipt(opts, key, work, original, ordinal)

        error ->
          error
      end
    end
  end

  defp remember_cursor(:worker, key, records, next), do: Process.put({__MODULE__, :cursor}, {key, records, next})
  defp remember_cursor(_scope, _key, _records, _next), do: :ok

  defp retry_receipt(opts, key, work, original, ordinal) do
    # A different slot may have used our ordinal. Read only the new
    # rows and recheck the slot and signature against the winning view.
    case read_checkpoints(opts, {original, ordinal}) do
      {:ok, latest, next} when next > ordinal ->
        publish(opts, key, work, latest, next, :receipt)

      {:ok, _, _} ->
        {:error, :conflict}

      error ->
        error
    end
  end

  defp stage(key, original, work) do
    Process.put(key, {original, MapSet.new()})

    try do
      case work.() do
        {:error, _reason} = error ->
          error

        result ->
          {records, touched} = Process.get(key)
          {:ok, result, records, touched}
      end
    after
      Process.delete(key)
    end
  end

  defp commit(opts, ordinal, original, records, touched) do
    keys = Enum.reject(touched, &(Map.get(original, &1) == Map.get(records, &1)))
    changes = Map.take(records, keys)
    removed = Enum.reject(keys, &Map.has_key?(records, &1))

    if keys == [] do
      {:ok, ordinal}
    else
      with :ok <- insert(opts, ordinal, changes, removed), do: {:ok, ordinal + 1}
    end
  end

  defp insert(opts, ordinal, changes, removed) do
    payload = {:jido_packed_checkpoint, 1, changes, removed}

    with true <- :erlang.external_size(payload) <= @max_bytes,
         {:ok, bytes} <- Term.encode_compact(payload),
         packed = <<@magic, bytes::binary>>,
         true <- byte_size(packed) <= @max_bytes do
      Store.compare_and_swap(opts[:store], checkpoint_key(opts[:key], ordinal), :not_found, packed)
    else
      false -> {:error, {:rejected, :packed_checkpoint_too_large}}
      error -> error
    end
  end

  defp read_checkpoints(opts, {initial, next} \\ {%{}, 0}) do
    {Ecto, ecto_opts} = opts[:store]
    key = opts[:key]

    with {:ok, rows} <- Ecto.read_range(checkpoint_key(key, next), key <> <<1>>, ecto_opts) do
      Enum.reduce_while(rows, {:ok, initial, next}, fn {row_key, bytes}, {:ok, records, ordinal} ->
        apply_checkpoint(key, row_key, bytes, records, ordinal)
      end)
    end
  end

  defp apply_checkpoint(key, row_key, bytes, records, ordinal) do
    with true <- row_key == checkpoint_key(key, ordinal),
         {:ok, changes, removed} <- decode(bytes) do
      {:cont, {:ok, records |> Map.drop(removed) |> Map.merge(changes), ordinal + 1}}
    else
      _invalid -> {:halt, {:error, :invalid_execution_checkpoint}}
    end
  end

  # The bare key reserves the execution ID for either persistence layout.
  # A successor has one ordinal, so competing writers cannot both commit it.
  defp checkpoint_key(key, 0), do: key
  defp checkpoint_key(key, ordinal), do: key <> <<0, ordinal::unsigned-big-64>>

  def inspect_record(bytes) do
    with {:ok, changes, removed} <- decode(bytes), do: {:ok, {:jido_packed_checkpoint, 1, changes, removed}}
  end

  defp decode(<<@magic, bytes::binary>> = packed) when byte_size(packed) <= @max_bytes do
    with {:ok, {:jido_packed_checkpoint, 1, changes, removed}} when is_map(changes) and is_list(removed) <-
           Term.decode(bytes, []),
         true <- Enum.all?(changes, fn {key, value} -> is_binary(key) and is_binary(value) end),
         false <- List.improper?(removed),
         true <- Enum.all?(removed, &is_binary/1) do
      {:ok, changes, removed}
    else
      _invalid -> {:error, :invalid_execution_checkpoint}
    end
  end

  defp decode(_bytes), do: {:error, :invalid_execution_checkpoint}

  defp transaction_key(opts), do: {__MODULE__, opts[:store], opts[:key]}
end
