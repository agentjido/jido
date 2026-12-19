defmodule Jido.Durable.Discovery do
  @moduledoc """
  Page and entry types for `Jido.Durable.list_executions/2`.

  Each entry describes one stored direct execution in the instance namespace.
  A prepared run has a saved command but no graph checkpoint yet. The saved
  state can lag a live worker. Use `Jido.Durable.status/2` before acting.

  Entries are ordered by storage run ID. This order has no time meaning.
  Use the opaque cursor with the same namespace and filter. A nil cursor
  in the response ends the scan. Each page reads the current database, so
  a concurrent change can affect later pages.
  """

  alias Jido.Durable.Ref
  alias Jido.Instance.RuntimeStore
  alias Jido.Persistence.{Config, Ecto, Store}
  alias Jido.Persistence.Ecto.{AgentRow, ExecutionRow}

  @typedoc "A reference and its saved progress without input or output payloads."
  @type entry :: %{
          ref: Ref.t(),
          revision: non_neg_integer(),
          state: :prepared | :ready | :waiting | :failed | :completed | :uncertain,
          next_wake_at: non_neg_integer() | nil
        }

  @typedoc "A bounded list and a cursor for the next page."
  @type page :: %{entries: [entry()], next_cursor: binary() | nil}

  @states %{
    "prepared" => :prepared,
    "ready" => :ready,
    "waiting" => :waiting,
    "failed" => :failed,
    "completed" => :completed,
    "uncertain" => :uncertain
  }

  @doc false
  @spec list(atom(), Config.t(), keyword()) :: {:ok, page()} | {:error, term()}
  def list(jido, %Config{execution_layout: :native, store: {Ecto, store}}, opts) do
    namespace = RuntimeStore.instance_namespace(jido)

    with {:ok, request} <- request(namespace, opts),
         {:ok, rows} <- Store.observed_read(:scan, :scan, Ecto, fn -> Ecto.discover_executions(store, request) end) do
      page(request, rows)
    end
  end

  def list(_, _, _), do: {:error, :discovery_not_supported}

  defp request(namespace, opts) do
    with true <- is_binary(namespace) and namespace != "",
         true <- Keyword.keyword?(opts) and Keyword.keys(opts) -- [:filter, :limit, :cursor] == [],
         filter = Keyword.get(opts, :filter, :all),
         true <- valid_filter?(filter),
         limit = Keyword.get(opts, :limit, 50),
         true <- limit in 1..100,
         {:ok, position} <- position(opts[:cursor], namespace, filter) do
      {:ok, %{namespace: namespace, filter: filter, position: position, limit: limit + 1}}
    else
      _ -> {:error, Jido.Error.validation_error("invalid Durable discovery options or cursor")}
    end
  end

  defp valid_filter?({:due_before, ms}), do: is_integer(ms) and ms in 0..9_223_372_036_854_775_807
  defp valid_filter?(value), do: value in [:all, :ready, :open_waits]

  # A cursor binds one position to its filter. The SQL query always takes
  # its namespace from the instance. No term or storage key is decoded here.
  defp position(nil, _, _), do: {:ok, nil}

  defp position(value, namespace, filter) when is_binary(value) and byte_size(value) == 64 do
    with {:ok, <<run::binary-size(16), _::256>>} <- Base.url_decode64(value, padding: false),
         true <- cursor(namespace, filter, run) == value do
      {:ok, run}
    else
      _ -> :invalid
    end
  end

  defp position(_, _, _), do: :invalid

  defp cursor(namespace, filter, run) do
    digest = ExecutionRow.digest({:discovery, 1, namespace, filter, run})
    Base.url_encode64(run <> digest, padding: false)
  end

  defp page(request, rows) do
    {visible, rest} = Enum.split(rows, request.limit - 1)
    entries = Enum.map(visible, &entry(request.namespace, &1))

    if Enum.any?(entries, &is_nil/1) do
      {:error, :invalid_execution_checkpoint}
    else
      next = if rest != [], do: cursor(request.namespace, request.filter, List.last(visible).run_id)
      {:ok, %{entries: entries, next_cursor: next}}
    end
  end

  defp entry(namespace, row) do
    id = AgentRow.original(row.execution_id)
    ref = %Ref{namespace: namespace, id: id}

    with <<_::128>> <- row.run_id,
         true <- is_binary(id) and id != "" and AgentRow.text(id) == row.execution_id,
         true <- ExecutionRow.key(Ref.execution_id(ref)) == row.key,
         true <- is_integer(row.revision) and row.revision >= 0,
         true <- is_nil(row.next_wake_at) or (is_integer(row.next_wake_at) and row.next_wake_at >= 0),
         {:ok, state} <- Map.fetch(@states, row.status) do
      %{ref: ref, revision: row.revision, state: state, next_wake_at: row.next_wake_at}
    else
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end
end
