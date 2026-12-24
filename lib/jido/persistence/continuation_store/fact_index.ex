defmodule Jido.Persistence.ContinuationStore.FactIndex do
  @moduledoc false

  alias Jido.Persistence.{Config, Store}
  alias Runic.Identity

  @page_size 16
  @attempts 8
  @invalid {:error, :invalid_execution_checkpoint}

  @type head :: :not_found | {non_neg_integer(), [term()], Store.condition()}

  # The head is the only mutable record. Seal a full head before replacing it.
  # Competing writers must seal the same contents at the same key. A crash
  # between writes leaves a duplicate that the next writer can verify and reuse.
  @spec add(Config.t(), binary(), term()) :: :ok | {:error, term()}
  def add(config, key, hash), do: add(config, key, hash, @attempts)

  defp add(_config, _key, _hash, 0), do: {:error, :conflict}

  defp add(config, key, hash, attempts) do
    with {:ok, head} <- head(config, key) do
      {count, hashes, condition} = if head == :not_found, do: {0, [], :not_found}, else: head

      cond do
        hash in hashes ->
          :ok

        length(hashes) >= @page_size ->
          start_page(config, key, hash, count, hashes, condition)

        true ->
          replace(config, key, condition, count, [hash | hashes])
      end
      |> case do
        {:error, :conflict} -> add(config, key, hash, attempts - 1)
        result -> result
      end
    end
  end

  defp start_page(config, key, hash, count, hashes, condition) do
    with :ok <- seal(config, page_key(key, count + 1), hashes) do
      replace(config, key, condition, count + 1, [hash])
    end
  end

  defp seal(config, key, hashes) do
    case replace(config, key, :not_found, 0, hashes) do
      {:error, :conflict} ->
        case page(config, key) do
          {:ok, ^hashes} -> :ok
          {:ok, _different} -> @invalid
          error -> error
        end

      result ->
        result
    end
  end

  defp replace(config, key, condition, count, hashes) do
    entries = Enum.map(hashes, &encode_fact_hash/1)
    record = if count == 0, do: {:jido_fact_index, 2, entries}, else: {:jido_fact_index, 3, {count, entries}}

    with {:ok, bytes} <- Config.encode(config, record) do
      Store.compare_and_swap(config.store, key, condition, bytes)
    end
  end

  @spec read(Config.t(), binary()) :: {:ok, [term()]} | {:error, term()}
  def read(config, key) do
    case head(config, key) do
      {:ok, :not_found} -> {:ok, []}
      {:ok, {count, hashes, _condition}} -> expand_pages(config, key, count, hashes, trusted: true)
      error -> error
    end
  end

  @spec expand(Config.t(), binary(), term()) :: {:ok, [term()]} | {:error, term()}
  def expand(config, key, record) do
    with {:ok, count, hashes} <- decode_head(record) do
      # Inspector reads must use the same safe decoding as the head.
      expand_pages(config, key, count, hashes, [])
    end
  end

  defp expand_pages(config, key, count, hashes, opts) do
    # Fold from the oldest page so each entry is copied once. A retry after
    # reserving a key but before writing its fact can repeat it on a later page.
    Enum.reduce_while(1..count//1, {:ok, []}, fn number, {:ok, older} ->
      case page(config, page_key(key, number), opts) do
        {:ok, page} -> {:cont, {:ok, [page | older]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, older} -> {:ok, Enum.uniq(Enum.concat([hashes | older]))}
      error -> error
    end
  end

  @spec head(Config.t(), binary()) :: {:ok, head()} | {:error, term()}
  def head(config, key), do: head(config, key, trusted: true)

  defp head(config, key, opts) do
    case Store.read(config.store, key) do
      {:ok, bytes, condition} ->
        with {:ok, record} <- Config.decode(config, bytes, opts),
             {:ok, count, hashes} <- decode_head(record) do
          {:ok, {count, hashes, condition}}
        else
          {:error, :deletion_pending} = pending -> pending
          _invalid -> @invalid
        end

      {:error, :not_found} ->
        {:ok, :not_found}

      error ->
        error
    end
  end

  defp decode_head({:jido_fact_index, 3, {count, [_ | _] = entries}}) when is_integer(count) and count > 0 do
    with {:ok, hashes} <- decode_fact_hashes(entries, []), do: {:ok, count, hashes}
  end

  defp decode_head(record) do
    with {:ok, hashes} <- decode_fact_index(record), do: {:ok, 0, hashes}
  end

  defp page(config, key, opts \\ [trusted: true]) do
    case head(config, key, opts) do
      {:ok, {0, hashes, _condition}} -> if full_page?(hashes), do: {:ok, hashes}, else: @invalid
      {:ok, _invalid} -> @invalid
      error -> error
    end
  end

  # Rewind only after removing the facts in the current head. At every
  # interruption point the head still names all remaining work. A full head
  # may have a duplicate page from an interrupted seal or a previous rewind.
  @spec collect(Config.t(), binary(), head(), ([term()] -> :ok | {:error, term()})) :: :ok | {:error, term()}
  def collect(_config, _key, :not_found, _delete), do: :ok

  def collect(config, key, {count, hashes, condition}, delete) do
    with :ok <- delete.(hashes),
         :ok <- delete_duplicate(config, key, count, hashes) do
      if count == 0 do
        remove(config, key)
      else
        collect_previous(config, key, count, condition, delete)
      end
    end
  end

  defp collect_previous(config, key, count, condition, delete) do
    with {:ok, previous} <- page(config, page_key(key, count)),
         :ok <- replace(config, key, condition, count - 1, previous),
         {:ok, head} <- head(config, key) do
      collect(config, key, head, delete)
    end
  end

  @spec check(term()) :: :ok | {:error, :invalid_execution_checkpoint | :deletion_pending}
  def check(record) do
    with {:ok, _count, _hashes} <- decode_head(record), do: :ok
  end

  # A deletion marker replaces the head and holds its record, so no writer can
  # change the pages. Remove the facts of each page before the page. A retry
  # finds the newest pages gone and continues at the first page that remains.
  @spec drain(Config.t(), binary(), term(), ([term()] -> :ok | {:error, term()})) :: :ok | {:error, term()}
  def drain(config, key, record, delete) do
    with {:ok, count, hashes} <- decode_head(record),
         :ok <- delete.(hashes),
         :ok <- delete_duplicate(config, key, count, hashes) do
      drain_pages(config, key, count, delete, true)
    end
  end

  defp drain_pages(_config, _key, 0, _delete, _newer_removed?), do: :ok

  defp drain_pages(config, key, number, delete, newer_removed?) do
    page_key = page_key(key, number)

    case head(config, page_key) do
      {:ok, :not_found} when newer_removed? ->
        drain_pages(config, key, number - 1, delete, true)

      {:ok, {0, hashes, _condition}} ->
        with :ok <- validate_page(hashes),
             :ok <- delete.(hashes),
             :ok <- remove(config, page_key),
             do: drain_pages(config, key, number - 1, delete, false)

      {:ok, _invalid} ->
        @invalid

      error ->
        error
    end
  end

  defp delete_duplicate(config, key, count, hashes) do
    if full_page?(hashes), do: remove(config, page_key(key, count + 1)), else: :ok
  end

  defp validate_page(hashes), do: if(full_page?(hashes), do: :ok, else: @invalid)
  defp full_page?(hashes), do: Enum.count_until(hashes, @page_size) >= @page_size

  defp remove(config, key) do
    case Store.delete(config.store, key) do
      {:error, :not_found} -> :ok
      result -> result
    end
  end

  defp page_key(key, number), do: key <> ":pages:" <> Integer.to_string(number) <> ":facts:index"

  defp encode_fact_hash(%Identity{scheme: :sha256, version: 1, domain: :fact_occurrence, digest: digest})
       when is_binary(digest) and byte_size(digest) == 32,
       do: digest

  defp encode_fact_hash(hash), do: {:opaque, hash}

  defp decode_fact_index({:jido_fact_index, 1, hashes}) when is_list(hashes) do
    if List.improper?(hashes), do: {:error, :invalid_execution_checkpoint}, else: {:ok, hashes}
  end

  defp decode_fact_index({:jido_fact_index, 2, entries}), do: decode_fact_hashes(entries, [])
  defp decode_fact_index({:jido_deleting, 1, _, _}), do: {:error, :deletion_pending}
  defp decode_fact_index(_record), do: {:error, :invalid_execution_checkpoint}

  defp decode_fact_hashes([], reversed), do: {:ok, Enum.reverse(reversed)}

  defp decode_fact_hashes([digest | rest], reversed) when is_binary(digest) and byte_size(digest) == 32 do
    hash = %Identity{scheme: :sha256, version: 1, domain: :fact_occurrence, digest: digest}
    decode_fact_hashes(rest, [hash | reversed])
  end

  defp decode_fact_hashes([{:opaque, hash} | rest], reversed), do: decode_fact_hashes(rest, [hash | reversed])
  defp decode_fact_hashes(_entries, _reversed), do: {:error, :invalid_execution_checkpoint}
end
