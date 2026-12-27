defmodule Jido.Persistence.Store do
  @moduledoc """
  Shared byte storage boundary for Jido runtimes.

  Call `open/1` before use. A store holds binary keys and values. `read/2`
  returns the bytes and a condition for the next atomic write. The condition
  is either the exact bytes or an opaque adapter token. `:not_found` is the
  condition for a missing key.

  `compare_and_swap/4` never implements a write with a separate read and put.
  A conflict means that no write occurred. A rejection means that the adapter
  finished a documented check before a write started. Any other failed write
  has an indeterminate outcome. Do not retry it without a new authoritative
  read and domain-level recovery decision.

  This module does not define keys, record formats, revisions, tombstones, or
  the runtime response to a failed write. The Agent, Topology, and other
  record owners define those rules.

  Store telemetry uses `[:jido, :persistence, :store, :start | :stop]`. It
  reports the operation, adapter module, and result status. It does not report
  keys, values, tokens, or adapter options.
  """

  alias Jido.Error
  alias Jido.Telemetry.Semantic

  @type key :: binary()
  @type value :: binary()
  @type token :: nonempty_binary()
  @type options :: keyword()
  @type condition :: :not_found | value() | {:token, token()}
  @type config :: {module(), keyword()}
  @type declaration :: module() | config() | nil | false
  @type cursor :: binary() | nil

  @doc "Validates Store options before an operation starts."
  @callback validate_options(options()) :: :ok | {:error, term()}

  @doc "Gets one binary value and an optional opaque read token."
  @callback get(key(), options()) ::
              {:ok, value()} | {:ok, value(), token()} | {:error, term()}

  @doc "Stores one value for explicit maintenance and replaces any prior value."
  @callback put(key(), value(), options()) :: :ok | {:error, term()}

  @doc "Atomically writes one value when the supplied read condition still holds."
  @callback compare_and_swap(key(), condition(), value(), options()) ::
              :ok | {:error, term()}

  @doc """
  Applies a Plugin change and the terminal checkpoint in one transaction.

  Accept only supported Plugins. Run the checkpoint function once, in the
  same process and transaction. Roll back on any error. Return its error
  unchanged, or `{:error, {:rejected, reason}}` for a known Plugin rejection
  with no committed writes. Report uncertain outcomes as `:indeterminate`.
  The change is transient and must stay out of logs and checkpoints.
  """
  @callback commit_with({module(), term()}, (-> :ok | {:error, term()}), options()) :: :ok | {:error, term()}

  @doc "Physically deletes one value for explicit maintenance."
  @callback delete(key(), options()) :: :ok | {:error, term()}

  @doc """
  Lists one prefix-bounded page of binary key/value pairs for inspection and export.

  Return at most the requested number of pairs. Return nil at the end.
  A nonterminal cursor must differ from the cursor in the request.
  """
  @callback scan(binary(), cursor(), pos_integer(), options()) ::
              {:ok, [{key(), value()}], cursor()} | {:error, term()}

  @optional_callbacks put: 3, scan: 4, commit_with: 3

  @doc false
  @spec commit_with(config(), {module(), term()} | nil, (-> :ok | {:error, term()})) :: :ok | {:error, term()}
  def commit_with(_store, nil, checkpoint), do: checkpoint.()

  def commit_with({adapter, opts}, change, checkpoint) do
    if function_exported?(adapter, :commit_with, 3) do
      safe_write(:commit_with, fn -> adapter.commit_with(change, checkpoint, opts) end)
    else
      {:error, {:rejected, :checkpoint_transaction_not_supported}}
    end
  end

  @doc "Validates a byte adapter and returns its normalized configuration."
  @spec open(declaration()) :: {:ok, config()} | {:error, term()}
  def open(config) do
    with {:ok, {adapter, opts} = normalized} <- normalize_result(config),
         :ok <- validate_adapter(adapter, opts) do
      {:ok, normalized}
    else
      {:ok, nil} -> {:error, :persistence_not_configured}
      {:error, _reason} = error -> error
    end
  end

  @doc "Returns bytes and the condition from one read of a validated store."
  @spec read(config(), binary()) :: {:ok, binary(), condition()} | {:error, term()}
  def read({adapter, opts}, key)
      when is_atom(adapter) and is_list(opts) and is_binary(key) do
    if Keyword.keyword?(opts) do
      observed_read(:load, :get, adapter, fn -> get(adapter, key, opts) end)
    else
      {:error, {:invalid_persistence_config, :options}}
    end
  end

  def read(_config, _key), do: {:error, {:invalid_store_input, :read}}

  @doc "Atomically writes bytes when the supplied read condition still holds."
  @spec compare_and_swap(config(), binary(), condition(), binary()) ::
          :ok | {:error, term()}
  def compare_and_swap({adapter, opts}, key, expected, value)
      when is_atom(adapter) and is_list(opts) and is_binary(key) and is_binary(value) do
    with true <- Keyword.keyword?(opts),
         :ok <- validate_condition(expected) do
      conditional_write(adapter, fn -> adapter.compare_and_swap(key, expected, value, opts) end)
    else
      false -> {:error, {:rejected, {:invalid_store_input, :options}}}
      {:error, _reason} = error -> error
    end
  end

  def compare_and_swap(_config, _key, _expected, _value),
    do: {:error, {:rejected, {:invalid_store_input, :compare_and_swap}}}

  @doc false
  @spec conditional_write(module(), (-> term())) :: :ok | {:error, term()}
  def conditional_write(adapter, write) do
    observed_write(:compare_and_swap, adapter, write)
  end

  @doc "Physically deletes one key from a validated Store."
  @spec delete(config(), binary()) :: :ok | {:error, term()}
  def delete({adapter, opts}, key)
      when is_atom(adapter) and is_list(opts) and is_binary(key) do
    if Keyword.keyword?(opts) do
      observed_write(:delete, adapter, fn -> adapter.delete(key, opts) end)
    else
      {:error, {:invalid_persistence_config, :options}}
    end
  end

  def delete(_config, _key), do: {:error, {:invalid_store_input, :delete}}

  @doc "Returns one optional scan page for inspection tools."
  @spec scan(config(), binary(), keyword()) ::
          {:ok, [{binary(), binary()}], cursor()} | {:error, term()}
  def scan(config, prefix, opts \\ [])

  def scan({adapter, adapter_opts}, prefix, opts)
      when is_atom(adapter) and is_list(adapter_opts) and is_binary(prefix) and is_list(opts) do
    with true <- Keyword.keyword?(adapter_opts) and Keyword.keyword?(opts),
         :ok <- validate_scan_options(opts) do
      scan_adapter(adapter, adapter_opts, prefix, opts)
    else
      false -> {:error, {:invalid_store_input, :scan}}
      {:error, _reason} = error -> error
    end
  end

  def scan(_config, _prefix, _opts), do: {:error, {:invalid_store_input, :scan}}

  defp scan_adapter(adapter, adapter_opts, prefix, opts) do
    if function_exported?(adapter, :scan, 4) do
      cursor = Keyword.get(opts, :cursor)
      limit = Keyword.get(opts, :limit, 100)

      observed_read(:scan, :scan, adapter, fn ->
        adapter.scan(prefix, cursor, limit, adapter_opts)
        |> validate_scan_page(prefix, cursor, limit)
      end)
    else
      {:error, :scan_not_supported}
    end
  end

  @doc false
  @spec observed_read(atom(), atom(), module(), (-> result)) :: result | {:error, term()} when result: term()
  def observed_read(event, operation, adapter, read) do
    observe(event, adapter, fn -> protect(operation, read) end)
  end

  defp observed_write(operation, adapter, write) do
    observe(operation, adapter, fn -> safe_write(operation, write) end)
  end

  defp validate_scan_page({:ok, entries, next_cursor} = page, prefix, cursor, limit)
       when is_list(entries) and (is_nil(next_cursor) or (is_binary(next_cursor) and next_cursor != cursor)) do
    if not List.improper?(entries) and length(entries) <= limit and
         Enum.all?(entries, &scan_entry?(&1, prefix)),
       do: page,
       else: invalid_adapter_result(:scan, :invalid_page)
  end

  defp validate_scan_page({:error, _reason} = error, _prefix, _cursor, _limit), do: error
  defp validate_scan_page(_reply, _prefix, _cursor, _limit), do: invalid_adapter_result(:scan, :invalid_page)

  defp scan_entry?({key, value}, prefix) when is_binary(key) and is_binary(value),
    do: String.starts_with?(key, prefix)

  defp scan_entry?(_entry, _prefix), do: false

  @doc false
  @spec protect(atom(), (-> result)) :: result | {:error, term()} when result: term()
  def protect(operation, fun) do
    fun.()
  rescue
    error -> persistence_failure(operation, :error, error)
  catch
    kind, reason -> persistence_failure(operation, kind, reason)
  end

  @doc false
  @spec normalize_adapter(term()) :: config() | nil
  def normalize_adapter(nil), do: nil
  def normalize_adapter(false), do: nil

  def normalize_adapter({adapter, opts}) when is_atom(adapter) and is_list(opts) do
    if Keyword.keyword?(opts) do
      {adapter, opts}
    else
      raise ArgumentError, "persistence adapter options must be a keyword list"
    end
  end

  def normalize_adapter(adapter) when is_atom(adapter), do: {adapter, []}

  def normalize_adapter(config) do
    raise ArgumentError, "invalid Jido persistence adapter: #{inspect(config)}"
  end

  defp normalize_result(config) do
    {:ok, normalize_adapter(config)}
  rescue
    error -> {:error, {:invalid_persistence_config, error}}
  end

  defp validate_adapter(adapter, opts) do
    with {:module, ^adapter} <- Code.ensure_loaded(adapter),
         true <- function_exported?(adapter, :validate_options, 1),
         true <- function_exported?(adapter, :get, 2),
         true <- function_exported?(adapter, :compare_and_swap, 4),
         true <- function_exported?(adapter, :delete, 2),
         :ok <- validate_adapter_options(adapter, opts) do
      :ok
    else
      {:error, {:invalid_persistence_options, _, _}} = error -> error
      _other -> invalid_adapter(adapter)
    end
  end

  defp validate_adapter_options(adapter, opts) do
    case adapter.validate_options(opts) do
      :ok -> :ok
      {:error, reason} -> {:error, {:invalid_persistence_options, adapter, reason}}
      result -> {:error, {:invalid_persistence_options, adapter, {:invalid_result, result}}}
    end
  rescue
    error -> {:error, {:invalid_persistence_options, adapter, {:error, error}}}
  catch
    kind, reason -> {:error, {:invalid_persistence_options, adapter, {kind, reason}}}
  end

  defp invalid_adapter(adapter), do: {:error, {:invalid_persistence_adapter, adapter}}

  defp get(adapter, key, opts) do
    adapter.get(key, opts) |> read_result()
  end

  defp read_result({:ok, value}) when is_binary(value), do: {:ok, value, value}

  defp read_result({:ok, value, token}) when is_binary(value) and is_binary(token) and byte_size(token) > 0,
    do: {:ok, value, {:token, token}}

  defp read_result(result) when is_tuple(result) and tuple_size(result) > 2 and elem(result, 0) == :ok,
    do: invalid_adapter_result(:get, :invalid_token_read)

  defp read_result({:error, _reason} = error), do: error
  defp read_result(result), do: invalid_adapter_result(:get, result)

  defp safe_write(operation, write) do
    result = invoke_write(write)

    case result do
      :ok ->
        :ok

      {:error, :conflict} = error ->
        error

      {:error, {:rejected, _reason}} = error ->
        error

      {:error, :indeterminate} = error ->
        error

      {:error, {:indeterminate, _reason}} = error ->
        error

      {:error, reason} ->
        {:error, {:indeterminate, reason}}

      {:callback_fault, kind, reason} ->
        {:error, {:indeterminate, persistence_failure_value(operation, kind, reason)}}

      invalid ->
        {:error, {:indeterminate, invalid_adapter_result_value(operation, invalid)}}
    end
  end

  defp invoke_write(write) do
    write.()
  rescue
    error -> {:callback_fault, :error, error}
  catch
    kind, reason -> {:callback_fault, kind, reason}
  end

  defp invalid_adapter_result(operation, result),
    do: {:error, invalid_adapter_result_value(operation, result)}

  defp persistence_failure(operation, kind, reason),
    do: {:error, persistence_failure_value(operation, kind, reason)}

  defp invalid_adapter_result_value(operation, result) do
    Error.execution_error("Persistence adapter returned an invalid result",
      details: %{
        code: :persistence_invalid_callback_result,
        operation: operation,
        result: result
      }
    )
  end

  defp persistence_failure_value(operation, kind, reason) do
    Error.execution_error("Persistence adapter operation failed",
      details: %{
        code: :persistence_callback_failed,
        operation: operation,
        kind: kind,
        reason: reason
      }
    )
  end

  defp validate_condition(:not_found), do: :ok
  defp validate_condition(value) when is_binary(value), do: :ok

  defp validate_condition({:token, token}) when is_binary(token) and byte_size(token) > 0,
    do: :ok

  defp validate_condition(_value),
    do: {:error, {:rejected, {:invalid_store_input, :condition}}}

  defp validate_scan_options(opts) do
    keys = Keyword.keys(opts)

    cond do
      keys -- [:cursor, :limit] != [] ->
        {:error, {:invalid_store_input, :scan_options}}

      keys -- Enum.uniq(keys) != [] ->
        {:error, {:invalid_store_input, :scan_options}}

      not (is_nil(Keyword.get(opts, :cursor)) or is_binary(Keyword.get(opts, :cursor))) ->
        {:error, {:invalid_store_input, :scan_cursor}}

      not (is_integer(Keyword.get(opts, :limit, 100)) and Keyword.get(opts, :limit, 100) > 0) ->
        {:error, {:invalid_store_input, :scan_limit}}

      true ->
        :ok
    end
  end

  defp observe(operation, adapter, fun) do
    Semantic.with_span(
      [:jido, :persistence, :store],
      %{operation: operation, adapter_module: adapter},
      %{},
      fun
    )
  end
end
