defmodule Jido.Persistence.Bedrock do
  @moduledoc """
  Bedrock persistence adapter for binary keys and values.

  The required `:repo` option names the application's `Bedrock.Repo` module.
  Your application supplies Bedrock and starts the cluster. The optional
  `:prefix` defaults to `"jido/"`. Jido stores every key under it. Use a prefix
  inside Bedrock's user keyspace, which ends before byte `0xFF`.

  Each operation runs in one `repo.transact/1`. A conditional write reads,
  compares and writes in the same serializable transaction, so a concurrent
  writer makes it conflict or retry inside Bedrock. The adapter rejects
  writes before the transaction if the value exceeds 131,071 bytes or the
  key including the prefix exceeds 16,384 bytes. Bedrock 0.7.2 can return
  a 131,072-byte value as an empty binary.
  """

  @behaviour Jido.Persistence.Store

  @default_prefix "jido/"
  # Bedrock 0.7.2 stores the length in 17 bits. A 131,072-byte value reads back as empty.
  @max_value 131_071
  @max_key 16 * 1024

  @impl true
  def validate_options(opts) do
    cond do
      not Keyword.keyword?(opts) ->
        {:error, "options must be a keyword list"}

      length(opts) != map_size(Map.new(opts)) ->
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
    {repo, base} = settings!(opts)

    case transact(repo, fn -> {:ok, repo.get(base <> key)} end) do
      {:ok, nil} -> {:error, :not_found}
      {:ok, value} when is_binary(value) -> {:ok, value}
      {:error, _} = error -> error
    end
  end

  @impl true
  def put(key, value, opts), do: write(key, :any, value, opts)

  @impl true
  def compare_and_swap(key, :not_found, value, opts), do: write(key, nil, value, opts)
  def compare_and_swap(key, expected, value, opts) when is_binary(expected), do: write(key, expected, value, opts)

  defp write(key, expected, value, opts) when is_binary(key) and is_binary(value) and is_list(opts) do
    {repo, base} = settings!(opts)

    cond do
      byte_size(value) > @max_value -> {:error, {:rejected, :value_too_large}}
      byte_size(base) + byte_size(key) > @max_key -> {:error, {:rejected, :key_too_large}}
      true -> transact(repo, fn -> swap(repo, base <> key, expected, value) end)
    end
  end

  defp swap(repo, key, expected, value) do
    if expected == :any or repo.get(key) == expected, do: repo.put(key, value), else: {:error, :conflict}
  end

  @impl true
  def delete(key, opts) when is_binary(key) and is_list(opts) do
    {repo, base} = settings!(opts)
    transact(repo, fn -> repo.clear(base <> key) end)
  end

  @impl true
  def scan(prefix, cursor, limit, opts)
      when is_binary(prefix) and (is_nil(cursor) or is_binary(cursor)) and is_integer(limit) and limit > 0 and
             is_list(opts) do
    {repo, base} = settings!(opts)
    # A cursor is the last key returned, so the next page starts just after it.
    first = if cursor, do: base <> cursor <> <<0>>, else: base <> prefix
    range = {first, strinc(base <> prefix)}

    read = fn -> {:ok, Enum.split(repo.get_range(range, limit: limit + 1), limit)} end

    with {:ok, {entries, rest}} <- transact(repo, read) do
      page = Enum.map(entries, fn {<<^base::binary, key::binary>>, value} -> {key, value} end)

      next = if rest != [], do: page |> List.last() |> elem(0)
      {:ok, page, next}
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

  defp settings!(opts) do
    case validate_options(opts) do
      :ok -> {Keyword.fetch!(opts, :repo), Keyword.get(opts, :prefix, @default_prefix)}
      {:error, reason} -> raise ArgumentError, "invalid Bedrock options: #{reason}"
    end
  end

  # The smallest key greater than every key that starts with the given bytes.
  defp strinc(bytes) do
    size = byte_size(bytes) - 1

    case bytes do
      <<head::binary-size(^size), 0xFF>> -> strinc(head)
      <<head::binary-size(^size), last>> -> head <> <<last + 1>>
    end
  end
end
