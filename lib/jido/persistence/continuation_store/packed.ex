defmodule Jido.Persistence.ContinuationStore.Packed do
  @moduledoc false
  @behaviour Jido.Persistence.Store

  alias Jido.Persistence.Codec.Term
  alias Jido.Persistence.{Config, Ecto, Store}
  alias Jido.Persistence.ContinuationStore.{FactIndex, ToolReceipt}

  @magic "JIDO_PACKED_EXEC"
  @max_bytes 1_048_576
  @empty_cursor %{records: %{}, next: 0, token: nil, pending: nil}

  @spec profile(Config.t(), binary()) :: Config.t()
  def profile(%Config{} = profile, key) do
    %{profile | store: {__MODULE__, [store: profile.store, key: key]}, direct_execution_layout: :separate}
  end

  @spec packed?(Config.t()) :: boolean()
  def packed?(%Config{store: {__MODULE__, _opts}}), do: true
  def packed?(%Config{}), do: false

  @spec packed_record?(term()) :: boolean()
  def packed_record?(<<@magic, _::binary>>), do: true
  def packed_record?(_bytes), do: false

  # Read the complete sequence once for status, result and delete. Writers
  # need at most two rows to reject an orphan or a mixed layout before replay.
  @spec detect(Config.t(), :read | :write) :: {:ok, Config.t()} | :empty | :separate | {:error, term()}
  def detect(%Config{store: {__MODULE__, opts}} = packed, access) do
    {Ecto, ecto_opts} = opts[:store]
    first = opts[:key]
    mode = if access == :read, do: :checkpoints, else: :layout

    case Ecto.read_range(first, first <> <<1>>, ecto_opts, mode) do
      {:ok, [{^first, <<@magic, _::binary>>, _} | _]} when access == :write ->
        {:ok, packed}

      {:ok, [{^first, <<@magic, _::binary>>, token} | _] = rows} ->
        with {:ok, cursor} <- fold(rows, first, @empty_cursor, :read) do
          {:ok, with_records(packed, Keyword.put(opts, :root_token, token), cursor.records)}
        end

      {:ok, []} ->
        :empty

      {:ok, [{^first, _, _}]} ->
        :separate

      {:ok, _} ->
        {:error, :invalid_execution_checkpoint}

      error ->
        error
    end
  end

  @spec snapshot(Config.t()) :: {:ok, Config.t()} | {:error, term()}
  def snapshot(%Config{store: {__MODULE__, opts}} = profile) do
    case Keyword.fetch(opts, :snapshot) do
      {:ok, _records} -> {:ok, profile}
      :error -> read_snapshot(profile, opts)
    end
  end

  def snapshot(%Config{} = profile), do: {:ok, profile}

  @spec view(Config.t()) :: {:ok, Config.t()} | {:error, term()}
  def view(%Config{} = profile) do
    case snapshot(profile) do
      {:error, :not_found} ->
        {__MODULE__, opts} = profile.store
        {:ok, with_records(profile, opts, %{})}

      result ->
        result
    end
  end

  @spec transaction(Config.t(), (-> result)) :: result | {:error, term()} when result: term()
  def transaction(%Config{store: {__MODULE__, opts}}, work), do: transact(opts, work)
  def transaction(%Config{}, work), do: work.()

  # The tool has returned. Only its receipt write can run more than once.
  @spec receipt(Config.t(), (-> result)) :: result | {:error, term()} when result: term()
  def receipt(%Config{store: {__MODULE__, opts}}, work), do: transact(opts, work, :receipt)
  def receipt(%Config{}, work), do: work.()

  # Stage the ordinary metadata fact and index against an empty view. Only
  # a confirmed insert authorizes the caller to use that view as a cursor.
  @spec claim(Config.t(), binary(), (-> {:ok, term()} | {:error, term()})) :: {:ok, map()} | {:error, term()}
  def claim(%Config{store: {__MODULE__, opts}}, index, work) do
    {Ecto, ecto_opts} = opts[:store]
    token = :crypto.strong_rand_bytes(16)

    with {:ok, {:ok, _sources}, records, touched} <- stage(transaction_key(opts), %{}, work),
         {:ok, packed} <- encode_changes(%{}, records, touched),
         :ok <- Ecto.claim_execution(opts[:key], packed, token, index, ecto_opts) do
      {:ok, advance(%{@empty_cursor | records: records}, token)}
    end
  end

  @spec seed(Config.t(), map()) :: :ok
  def seed(%Config{store: {__MODULE__, opts}}, cursor) do
    Process.put({__MODULE__, :cursor}, {transaction_key(opts), cursor})
    :ok
  end

  # Only a Runic Worker uses this entry point. Its cursor dies with the
  # Worker. A new owner always reconstructs the committed view from Ecto.
  @spec checkpoint(Config.t(), (-> result)) :: result | {:error, term()} when result: term()
  def checkpoint(%Config{store: {__MODULE__, opts}} = profile, work) do
    key = transaction_key(opts)

    case Process.get({__MODULE__, :cursor}) do
      {^key, cursor} -> publish(opts, cursor, work, {:worker, profile})
      _ -> update_record(opts, work, {:worker, profile})
    end
  end

  def checkpoint(%Config{}, work), do: work.()

  # Runic saves facts and appends the matching events in the same worker.
  # Stage only those facts. Runic retains the original events on write failure.
  @spec stage_fact(term(), term(), term()) :: :ok
  def stage_fact(id, hash, value) do
    key = {__MODULE__, :facts, id}
    Process.put(key, [{hash, value} | Process.get(key, [])])
    :ok
  end

  @spec take_facts(term()) :: [{term(), term()}]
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
  # sequence. Pass the identity of that execution to the PostgreSQL lock.
  @spec delete_execution(keyword()) :: :ok | {:error, term()}
  def delete_execution(opts) do
    {Ecto, ecto_opts} = opts[:store]
    Ecto.delete_checkpoints(opts[:key], ecto_opts, opts[:root_token])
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
    with {:ok, cursor} <- read_checkpoints(opts),
         true <- cursor.next > 0 do
      {:ok, with_records(profile, opts, cursor.records)}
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
        with {:ok, cursor} <- read_checkpoints(opts), do: {:ok, cursor.records}

      records ->
        {:ok, records}
    end
  end

  defp transact(opts, work, scope \\ :once) do
    key = transaction_key(opts)

    cond do
      Keyword.has_key?(opts, :snapshot) -> {:error, {:rejected, :packed_snapshot_read_only}}
      Process.get(key) -> work.()
      true -> update_record(opts, work, scope)
    end
  end

  defp update_record(opts, work, scope) do
    case {scope, read_checkpoints(opts)} do
      {{:worker, _}, {:ok, %{next: 0}}} -> {:error, :invalid_execution_checkpoint}
      {_, {:ok, cursor}} -> publish(opts, cursor, work, scope)
      {_, error} -> error
    end
  end

  defp publish(opts, cursor, work, scope) do
    key = transaction_key(opts)

    with {:ok, result, records, touched} <- stage(key, cursor.records, work),
         {:ok, packed} <- encode_changes(cursor.records, records, touched) do
      case commit(opts, cursor, packed) do
        {:ok, next} ->
          remember_cursor(scope, key, %{next | records: records})
          result

        {:error, :conflict} when scope != :once ->
          retry_publish(opts, cursor, work, scope)

        {:indeterminate, token, error} ->
          remember_cursor(scope, key, %{cursor | pending: {token, error}})
          error

        error ->
          error
      end
    end
  end

  # Only re-stage saved data. The Action or tool has already returned.
  defp retry_publish(opts, cursor, work, scope) do
    with {:ok, latest} <- refresh(opts, cursor, scope), do: publish(opts, latest, work, scope)
  end

  defp remember_cursor({:worker, _}, key, cursor), do: Process.put({__MODULE__, :cursor}, {key, cursor})
  defp remember_cursor(_scope, _key, _cursor), do: :ok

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

  defp encode_changes(original, records, touched) do
    keys = Enum.reject(touched, &(Map.get(original, &1) == Map.get(records, &1)))

    if keys == [] do
      {:ok, nil}
    else
      encode(Map.take(records, keys), Enum.reject(keys, &Map.has_key?(records, &1)))
    end
  end

  defp encode(changes, removed) do
    payload = {:jido_packed_checkpoint, 1, changes, removed}

    with true <- :erlang.external_size(payload) <= @max_bytes,
         {:ok, bytes} <- Term.encode_compact(payload),
         packed = <<@magic, bytes::binary>>,
         true <- byte_size(packed) <= @max_bytes do
      {:ok, packed}
    else
      false -> {:error, {:rejected, :packed_checkpoint_too_large}}
      error -> error
    end
  end

  # Runic retains pending events after a lost reply. On a second save, accept
  # only this worker's exact write at the original ordinal. Never append it again.
  defp commit(opts, %{pending: {token, error}} = cursor, packed) do
    key = checkpoint_key(opts[:key], cursor.next)

    case suffix(opts, cursor) do
      {:ok, [{^key, ^packed, ^token}]} -> {:ok, advance(cursor, token)}
      _ -> error
    end
  end

  defp commit(_opts, cursor, nil), do: {:ok, cursor}

  defp commit(opts, %{next: 0} = cursor, packed) do
    with :ok <- Store.compare_and_swap(opts[:store], opts[:key], :not_found, packed), do: {:ok, advance(cursor, nil)}
  end

  defp commit(opts, cursor, packed) do
    {Ecto, ecto_opts} = opts[:store]
    key = checkpoint_key(opts[:key], cursor.next)
    guard = {checkpoint_key(opts[:key], cursor.next - 1), cursor.token, opts[:key] <> <<1>>}
    token = :crypto.strong_rand_bytes(16)

    case Ecto.append_checkpoint(key, packed, token, guard, ecto_opts) do
      :ok -> {:ok, advance(cursor, token)}
      {:error, {:indeterminate, _}} = error -> {:indeterminate, token, error}
      error -> error
    end
  end

  defp advance(cursor, token), do: %{cursor | next: cursor.next + 1, token: token, pending: nil}

  defp read_checkpoints(opts) do
    with {:ok, rows} <- suffix(opts, @empty_cursor), do: fold(rows, opts[:key], @empty_cursor, :read)
  end

  defp refresh(opts, cursor, scope) do
    case suffix(opts, cursor) do
      {:ok, []} -> {:error, :conflict}
      {:ok, rows} -> fold(rows, opts[:key], cursor, scope)
      error -> error
    end
  end

  # Include the predecessor in the same read. Deletion or replacement must
  # invalidate the cursor even if the execution ID is reused.
  defp suffix(opts, %{next: next, token: token}) do
    {Ecto, ecto_opts} = opts[:store]
    first = checkpoint_key(opts[:key], max(next - 1, 0))

    case Ecto.read_range(first, opts[:key] <> <<1>>, ecto_opts, :checkpoints) do
      {:ok, rows} when next == 0 -> {:ok, rows}
      {:ok, [{^first, _, ^token} | rows]} -> {:ok, rows}
      {:ok, _} -> {:error, :conflict}
      error -> error
    end
  end

  defp fold(rows, key, cursor, scope) do
    Enum.reduce_while(rows, {:ok, cursor}, fn {row_key, bytes, token}, {:ok, current} ->
      with true <- row_key == checkpoint_key(key, current.next),
           {:ok, changes, removed} <- decode(bytes),
           :ok <- check_suffix(scope, changes, removed) do
        records = current.records |> Map.drop(removed) |> Map.merge(changes)
        {:cont, {:ok, advance(%{current | records: records}, token)}}
      else
        {:error, :conflict} -> {:halt, {:error, :conflict}}
        _invalid -> {:halt, {:error, :invalid_execution_checkpoint}}
      end
    end)
  end

  # A worker may merge receipts, never another worker's graph or events.
  defp check_suffix({:worker, profile}, changes, []) do
    {indices, receipts} = Enum.split_with(changes, fn {key, _} -> String.ends_with?(key, ":facts:index") end)

    if indices != [] and receipts != [] and Enum.all?(indices, &index?(profile, &1)) and
         Enum.all?(receipts, &receipt?(profile, &1)),
       do: :ok,
       else: {:error, :conflict}
  end

  defp check_suffix({:worker, _}, _, _), do: {:error, :conflict}
  defp check_suffix(_, _, _), do: :ok

  defp index?(profile, {_key, bytes}) do
    case Config.decode(profile, bytes) do
      {:ok, index} -> FactIndex.check(index) == :ok
      _ -> false
    end
  end

  defp receipt?(profile, {key, bytes}) do
    with true <- String.contains?(key, ":facts:"),
         {:ok, receipt} <- Config.decode(profile, bytes) do
      ToolReceipt.valid_record?(receipt)
    else
      _ -> false
    end
  end

  # The bare key reserves the execution ID for either persistence layout.
  # A successor has one ordinal, so competing writers cannot both commit it.
  defp checkpoint_key(key, 0), do: key
  defp checkpoint_key(key, ordinal), do: key <> <<0, ordinal::unsigned-big-64>>

  @spec inspect_record(binary()) ::
          {:ok, {:jido_packed_checkpoint, 1, map(), [binary()]}} | {:error, :invalid_execution_checkpoint}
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
