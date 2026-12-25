defmodule Jido.Persistence.Bedrock do
  @moduledoc """
  Experimental Bedrock persistence adapter for binary keys and values.

  This adapter stays experimental until a test lane against a live Bedrock
  cluster passes. Its tests use an in-memory repo double that follows the
  documented `Bedrock.Repo` callbacks.

  The required `:repo` option names the application's `Bedrock.Repo` module.
  Jido calls it at runtime and has no dependency on Bedrock. The optional
  `:prefix` defaults to `"jido/"`; every key is stored under it. Use a prefix
  inside Bedrock's user keyspace, which ends before byte `0xFF`.

  Each operation runs in one `repo.transact/1`. A conditional write reads,
  compares and writes in the same serializable transaction, so a concurrent
  writer makes it conflict or retry inside Bedrock. Bedrock limits values to
  128 KiB and keys to 16 KiB; larger writes are rejected before a transaction
  starts.
  """

  @behaviour Jido.Persistence.Store

  @default_prefix "jido/"
  @max_value 128 * 1024
  @max_key 16 * 1024

  @impl true
  def validate_options(opts) do
    cond do
      not Keyword.keyword?(opts) ->
        {:error, "options must be a keyword list"}

      Keyword.keys(opts) -- Enum.uniq(Keyword.keys(opts)) != [] ->
        {:error, "options must be unique"}

      Keyword.keys(opts) -- [:repo, :prefix] != [] ->
        {:error, "supports only :repo and :prefix options"}

      not repo?(opts[:repo]) ->
        {:error, "requires a loaded :repo module that exports transact/1, get/1, put/2, clear/1 and get_range/2"}

      not match?(<<_, _::binary>>, Keyword.get(opts, :prefix, @default_prefix)) ->
        {:error, ":prefix must be a nonempty string"}

      true ->
        :ok
    end
  end

  defp repo?(repo) do
    is_atom(repo) and repo != nil and Code.ensure_loaded?(repo) and
      Enum.all?([transact: 1, get: 1, put: 2, clear: 1, get_range: 2], fn {f, a} ->
        function_exported?(repo, f, a)
      end)
  end

  @impl true
  def get(key, opts) when is_binary(key) and is_list(opts) do
    repo = repo!(opts)

    case transact(repo, fn -> {:ok, repo.get(full(key, opts))} end) do
      {:ok, nil} -> {:error, :not_found}
      {:ok, value} when is_binary(value) -> {:ok, value}
      {:error, _} = error -> error
    end
  end

  @impl true
  def put(key, value, opts) when is_binary(key) and is_binary(value) and is_list(opts) do
    repo = repo!(opts)

    with :ok <- check_size(key, value, opts) do
      transact(repo, fn -> repo.put(full(key, opts), value) end)
    end
  end

  @impl true
  def compare_and_swap(key, expected, value, opts)
      when is_binary(key) and (expected == :not_found or is_binary(expected)) and is_binary(value) and
             is_list(opts) do
    repo = repo!(opts)
    stored = full(key, opts)

    with :ok <- check_size(key, value, opts) do
      transact(repo, fn -> swap(repo, stored, expected, value) end)
    end
  end

  @impl true
  def delete(key, opts) when is_binary(key) and is_list(opts) do
    repo = repo!(opts)
    transact(repo, fn -> repo.clear(full(key, opts)) end)
  end

  @impl true
  def scan(prefix, cursor, limit, opts)
      when is_binary(prefix) and (is_nil(cursor) or is_binary(cursor)) and is_integer(limit) and limit > 0 and
             is_list(opts) do
    repo = repo!(opts)
    base = Keyword.get(opts, :prefix, @default_prefix)
    # A cursor is the last key returned, so the next page starts just after it.
    first = if cursor, do: base <> cursor <> <<0>>, else: base <> prefix
    range = {first, strinc(base <> prefix)}

    with {:ok, entries} <- transact(repo, fn -> {:ok, Enum.to_list(repo.get_range(range, limit: limit + 1))} end) do
      page =
        for {stored, value} <- Enum.take(entries, limit),
            do: {binary_part(stored, byte_size(base), byte_size(stored) - byte_size(base)), value}

      next = if length(entries) > limit, do: page |> List.last() |> elem(0)
      {:ok, page, next}
    end
  end

  defp swap(repo, stored, expected, value) do
    if matches?(repo.get(stored), expected), do: repo.put(stored, value), else: {:error, :conflict}
  end

  defp matches?(nil, :not_found), do: true
  defp matches?(current, expected) when is_binary(current), do: current == expected
  defp matches?(_, _), do: false

  defp check_size(key, value, opts) do
    cond do
      byte_size(value) > @max_value -> {:error, {:rejected, :value_too_large}}
      byte_size(full(key, opts)) > @max_key -> {:error, {:rejected, :key_too_large}}
      true -> :ok
    end
  end

  defp transact(repo, fun) do
    case repo.transact(fun) do
      :ok -> :ok
      {:ok, _} = ok -> ok
      {:error, _} = error -> error
      other -> {:error, {:invalid_bedrock_result, other}}
    end
  rescue
    error -> {:error, error}
  end

  defp repo!(opts) do
    case validate_options(opts) do
      :ok -> Keyword.fetch!(opts, :repo)
      {:error, reason} -> raise ArgumentError, "invalid Bedrock options: #{reason}"
    end
  end

  defp full(key, opts), do: Keyword.get(opts, :prefix, @default_prefix) <> key

  # The smallest key greater than every key that starts with the given bytes.
  defp strinc(bytes) do
    size = byte_size(bytes) - 1

    case bytes do
      <<head::binary-size(^size), 0xFF>> -> strinc(head)
      <<head::binary-size(^size), last>> -> head <> <<last + 1>>
    end
  end
end
