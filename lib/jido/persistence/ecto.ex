if Code.ensure_loaded?(Ecto.Schema) do
  defmodule Jido.Persistence.Ecto.Record do
    @moduledoc """
    Default schema for `Jido.Persistence.Ecto`.

    The host application owns the matching database migration. The table has
    one row for each binary Jido storage key. `write_token` is private adapter
    data. It makes a successful same-value compare-and-swap change a physical
    column, so affected-row counts stay reliable.
    """

    use Ecto.Schema

    @type t() :: %__MODULE__{
            __meta__: Ecto.Schema.Metadata.t(),
            key: binary() | nil,
            value: binary() | nil,
            write_token: binary() | nil
          }

    @primary_key {:key, :binary, autogenerate: false}
    schema "jido_persistence_records" do
      field(:value, :binary)
      field(:write_token, :binary)
    end
  end
end

if Code.ensure_loaded?(Ecto.Query) and Code.ensure_loaded?(Ecto.Adapters.SQL) do
  defmodule Jido.Persistence.Ecto.Implementation do
    @moduledoc false

    @behaviour Jido.Persistence.Store

    @default_schema Jido.Persistence.Ecto.Record
    @supported_adapters [
      :"Elixir.Ecto.Adapters.Postgres",
      :"Elixir.Ecto.Adapters.SQLite3"
    ]
    @required_schema_fields MapSet.new([:key, :value, :write_token])
    @reserved_repo_options [:conflict_target, :on_conflict]

    import Ecto.Query, only: [from: 2]

    @impl true
    def validate_options(opts) do
      with :ok <- validate_keyword_options(opts),
           {:ok, repo} <- fetch_repo(opts),
           {:ok, _adapter} <- validate_repo(repo),
           {:ok, schema} <- fetch_schema(opts),
           :ok <- validate_schema(schema) do
        validate_repo_options(schema, repo_options(opts))
      end
    end

    @impl true
    def get(key, opts) when is_binary(key) and is_list(opts) do
      validate_options!(opts)
      repo = Keyword.fetch!(opts, :repo)
      schema = Keyword.get(opts, :schema, @default_schema)

      protect_operation(fn ->
        case repo.get(schema, key, repo_options(opts)) do
          nil ->
            {:error, :not_found}

          %{value: value} when is_binary(value) ->
            {:ok, value}

          result ->
            {:error, {:invalid_ecto_result, result}}
        end
      end)
    end

    @spec read_agent_row(binary(), keyword()) :: {:ok, Jido.Persistence.Ecto.Agent.t()} | {:error, term()}
    def read_agent_row(key, opts) do
      {repo, source, options} = agent_context(opts)

      protect_operation(fn ->
        case repo.get(source, key, options) do
          nil -> {:error, :not_found}
          %{key: ^key, write_token: <<_::128>>} = row -> {:ok, row}
          _other -> {:error, :invalid_persistence_record}
        end
      end)
    end

    @spec write_agent_row(binary(), :not_found | {:token, binary()} | term(), map(), keyword()) ::
            :ok | {:error, term()}
    def write_agent_row(key, condition, fields, opts) do
      {repo, source, options} = agent_context(opts)

      protect_write(repo, fn ->
        now = DateTime.utc_now()
        changes = Map.merge(fields, %{updated_at: now, write_token: write_token()})

        case condition do
          :not_found ->
            row = Map.merge(changes, %{key: key, inserted_at: now})
            insert_records(repo, source, [row], insert_only(options))

          {:token, <<_::128>> = token} ->
            query = from(row in source, where: row.key == ^key and row.write_token == ^token)
            update_record(repo, query, [set: Map.to_list(changes)], options)

          _invalid ->
            {:error, {:rejected, :invalid_write_condition}}
        end
      end)
    end

    @spec execution(keyword(), binary() | nil, :read | :write, term()) :: :ok | {:ok, term()} | {:error, term()}
    def execution(opts, key, operation, request) do
      {repo, source, options} = sql_context(opts)
      work = fn -> Jido.Persistence.Ecto.Executions.run(repo, source, options, key, request) end

      case operation do
        :read -> protect_operation(work)
        :write -> protect_write(repo, work)
      end
    end

    @spec discover_executions(keyword(), map()) :: {:ok, [map()]} | {:error, term()}
    def discover_executions(opts, page) do
      {repo, source, options} = sql_context(opts)
      protect_operation(fn -> Jido.Persistence.Ecto.Executions.discover(repo, source, options, page) end)
    end

    defp agent_context(opts) do
      {repo, source, options} = sql_context(opts)
      table = Jido.Persistence.Ecto.Agent.table_name(source, repo.__adapter__())
      {repo, {table, Jido.Persistence.Ecto.Agent}, options}
    end

    defp sql_context(opts) do
      validate_options!(opts)
      schema = Keyword.get(opts, :schema, @default_schema)
      repo = Keyword.fetch!(opts, :repo)
      options = repo_options(opts)
      prefix = schema.__schema__(:prefix)
      options = if prefix, do: Keyword.put_new(options, :prefix, prefix), else: options
      {repo, schema.__schema__(:source), options}
    end

    @spec read_range(binary(), binary(), keyword(), :values | :checkpoints | :layout) ::
            {:ok, [{binary(), binary()} | {binary(), binary(), binary()}]} | {:error, term()}
    def read_range(first, last, opts, mode) do
      validate_options!(opts)
      repo = Keyword.fetch!(opts, :repo)
      schema = Keyword.get(opts, :schema, @default_schema)

      query =
        from(record in schema,
          where: record.key >= ^first and record.key < ^last,
          order_by: record.key
        )

      query =
        case mode do
          :values -> from(r in query, select: {r.key, r.value})
          :checkpoints -> from(r in query, select: {r.key, r.value, r.write_token})
          :layout -> from(r in query, select: {r.key, r.value, r.write_token}, limit: 2)
        end

      protect_operation(fn -> {:ok, repo.all(query, repo_options(opts))} end)
    end

    @impl true
    def put(key, value, opts)
        when is_binary(key) and is_binary(value) and is_list(opts) do
      validate_options!(opts)
      repo = Keyword.fetch!(opts, :repo)
      schema = Keyword.get(opts, :schema, @default_schema)
      records = [record_attributes(key, value)]

      protect_write(repo, fn ->
        case repo.insert_all(schema, records, upsert_options(opts)) do
          {1, _returned} -> :ok
          result -> {:error, {:invalid_ecto_result, result}}
        end
      end)
    end

    @impl true
    def compare_and_swap(key, expected, value, opts)
        when is_binary(key) and (expected == :not_found or is_binary(expected)) and
               is_binary(value) and is_list(opts) do
      validate_options!(opts)
      repo = Keyword.fetch!(opts, :repo)

      protect_write(repo, fn ->
        case expected do
          :not_found -> insert_missing(key, value, opts)
          expected_value -> update_expected(key, expected_value, value, opts)
        end
      end)
    end

    # The metadata key reserves the ID in both layouts. An interrupted
    # separate deletion can leave only its index. Never adopt a stray suffix.
    @spec claim_execution(binary(), binary(), binary(), binary(), keyword()) :: :ok | {:error, term()}
    def claim_execution(key, value, token, index, opts) do
      validate_options!(opts)
      schema = Keyword.get(opts, :schema, @default_schema)
      limit = key <> <<1>>

      occupied =
        from(r in schema,
          where: (r.key >= ^key and r.key < ^limit) or r.key == ^index,
          select: r.key
        )

      source = from(_ in fragment("(SELECT 1 AS id)"), where: not exists(occupied))
      insert_checkpoint(source, key, value, token, opts, :claim)
    end

    # Check the last confirmed row and the whole remaining key range in the
    # INSERT. The unique key also arbitrates concurrent attempts at this slot.
    @spec append_checkpoint(binary(), binary(), binary(), {binary(), binary(), binary()}, keyword()) ::
            :ok | {:error, term()}
    def append_checkpoint(key, value, token, {previous, expected, limit}, opts) do
      validate_options!(opts)
      repo = Keyword.fetch!(opts, :repo)
      schema = Keyword.get(opts, :schema, @default_schema)
      later = from(r in schema, where: r.key > ^previous and r.key < ^limit, select: r.key)
      source = from(r in schema, where: r.key == ^previous and r.write_token == ^expected and not exists(later))

      # Every ordinal shares the same lock with deletion. Locking only the
      # predecessor would leave later appends outside the delete barrier.
      source =
        if repo.__adapter__() == Ecto.Adapters.Postgres do
          head = binary_part(limit, 0, byte_size(limit) - 1)
          root = from(r in schema, where: r.key == ^head, select: r.key, lock: "FOR KEY SHARE")
          from(r in source, where: exists(root))
        else
          source
        end

      insert_checkpoint(source, key, value, token, opts, :append)
    end

    defp insert_checkpoint(source, key, value, token, opts, operation) do
      repo = Keyword.fetch!(opts, :repo)
      schema = Keyword.get(opts, :schema, @default_schema)

      query =
        from(r in source,
          select: %{key: type(^key, :binary), value: type(^value, :binary), write_token: type(^token, :binary)}
        )

      options =
        Keyword.put_new(insert_options(opts), :cache_statement, "jido_#{operation}_#{schema.__schema__(:source)}")

      protect_write(repo, fn -> insert_records(repo, schema, query, options) end)
    end

    @spec delete_checkpoints(binary(), keyword(), binary() | nil) :: :ok | {:error, term()}
    def delete_checkpoints(key, opts, expected) do
      validate_options!(opts)
      repo = Keyword.fetch!(opts, :repo)
      schema = Keyword.get(opts, :schema, @default_schema)
      last = key <> <<1>>
      rows = from(r in schema, where: r.key >= ^key and r.key < ^last)

      if repo.__adapter__() == Ecto.Adapters.Postgres do
        root = from(r in schema, where: r.key == ^key, select: r.write_token, lock: "FOR UPDATE")

        protect_write(repo, fn -> delete_locked(repo, root, rows, expected, repo_options(opts)) end)
      else
        delete_rows(rows, opts)
      end
    end

    # The DELETE needs a new snapshot after it waits for prior appends.
    # A single statement can miss rows inserted while it waited for the lock.
    defp delete_locked(repo, root, rows, expected, options) do
      result =
        repo.transact(
          fn ->
            repo.query!("SET TRANSACTION ISOLATION LEVEL READ COMMITTED", [], options)

            case repo.one(root, options) do
              nil ->
                {:ok, 0}

              token when is_nil(expected) or token == expected ->
                {count, _} = repo.delete_all(rows, options)
                {:ok, count}

              _replaced ->
                {:error, :conflict}
            end
          end,
          options
        )

      case result do
        {:ok, _} -> :ok
        error -> error
      end
    end

    @impl true
    def delete(key, opts) when is_binary(key) and is_list(opts) do
      validate_options!(opts)
      schema = Keyword.get(opts, :schema, @default_schema)
      delete_rows(from(record in schema, where: field(record, :key) == ^key), opts)
    end

    defp delete_rows(query, opts) do
      repo = Keyword.fetch!(opts, :repo)

      protect_write(repo, fn ->
        case repo.delete_all(query, repo_options(opts)) do
          {count, _returned} when is_integer(count) and count >= 0 -> :ok
          result -> {:error, {:invalid_ecto_result, result}}
        end
      end)
    end

    defp insert_missing(key, value, opts) do
      repo = Keyword.fetch!(opts, :repo)
      schema = Keyword.get(opts, :schema, @default_schema)
      insert_records(repo, schema, [record_attributes(key, value)], insert_options(opts))
    end

    defp insert_records(repo, schema, records, options) do
      write_result(repo.insert_all(schema, records, options))
    end

    defp update_expected(key, expected, value, opts) do
      repo = Keyword.fetch!(opts, :repo)
      schema = Keyword.get(opts, :schema, @default_schema)

      query =
        from(record in schema,
          where: field(record, :key) == ^key and field(record, :value) == ^expected
        )

      updates = [set: [value: value, write_token: write_token()]]

      update_record(repo, query, updates, repo_options(opts))
    end

    defp update_record(repo, query, updates, options) do
      write_result(repo.update_all(query, updates, options))
    end

    defp write_result({1, _returned}), do: :ok
    defp write_result({0, _returned}), do: {:error, :conflict}
    defp write_result(result), do: {:error, {:indeterminate, {:invalid_ecto_result, result}}}

    defp record_attributes(key, value),
      do: %{key: key, value: value, write_token: write_token()}

    defp insert_options(opts), do: insert_only(repo_options(opts))

    defp insert_only(options), do: Keyword.merge(options, on_conflict: :nothing, conflict_target: [:key])

    defp upsert_options(opts) do
      Keyword.merge(repo_options(opts),
        on_conflict: {:replace, [:value, :write_token]},
        conflict_target: [:key]
      )
    end

    defp validate_keyword_options(opts) do
      cond do
        not Keyword.keyword?(opts) ->
          {:error, "options must be a keyword list"}

        Enum.any?(Keyword.keys(opts), &(&1 not in [:repo, :schema, :repo_options])) ->
          {:error, "supports only :repo, :schema, and :repo_options options"}

        Keyword.keys(opts) -- Enum.uniq(Keyword.keys(opts)) != [] ->
          {:error, "options must be unique"}

        true ->
          :ok
      end
    end

    defp fetch_repo(opts) do
      case Keyword.fetch(opts, :repo) do
        {:ok, repo} when is_atom(repo) -> {:ok, repo}
        _other -> {:error, "requires a :repo module"}
      end
    end

    defp validate_repo(repo) do
      with {:module, ^repo} <- Code.ensure_loaded(repo),
           true <- function_exported?(repo, :__adapter__, 0),
           adapter when adapter in @supported_adapters <- repo.__adapter__(),
           true <- function_exported?(repo, :get, 3),
           true <- function_exported?(repo, :insert_all, 3),
           true <- function_exported?(repo, :update_all, 3),
           true <- function_exported?(repo, :delete_all, 2) do
        {:ok, adapter}
      else
        adapter when is_atom(adapter) and not is_boolean(adapter) ->
          {:error, "Ecto adapter #{inspect(adapter)} is not supported"}

        _other ->
          {:error, ":repo must implement Ecto.Repo with a supported SQL adapter"}
      end
    rescue
      error -> {:error, ":repo validation failed: #{Exception.message(error)}"}
    catch
      kind, reason -> {:error, ":repo validation failed: #{inspect({kind, reason})}"}
    end

    defp fetch_schema(opts) do
      case Keyword.get(opts, :schema, @default_schema) do
        schema when is_atom(schema) -> {:ok, schema}
        _other -> {:error, ":schema must be an Ecto schema module"}
      end
    end

    defp validate_schema(schema) do
      with {:module, ^schema} <- Code.ensure_loaded(schema),
           true <- function_exported?(schema, :__schema__, 1),
           [:key] <- schema.__schema__(:primary_key),
           :binary <- schema.__schema__(:type, :key),
           :binary <- schema.__schema__(:type, :value),
           :binary <- schema.__schema__(:type, :write_token),
           fields <- MapSet.new(schema.__schema__(:fields)),
           true <- MapSet.equal?(fields, @required_schema_fields) do
        :ok
      else
        _other ->
          {:error, ":schema must have only a binary :key primary key and binary :value and :write_token fields"}
      end
    rescue
      error -> {:error, ":schema validation failed: #{Exception.message(error)}"}
    catch
      kind, reason -> {:error, ":schema validation failed: #{inspect({kind, reason})}"}
    end

    defp validate_repo_options(schema, repo_options) do
      prefix = schema.__schema__(:prefix)

      cond do
        not Keyword.keyword?(repo_options) ->
          {:error, ":repo_options must be a keyword list"}

        Enum.any?(@reserved_repo_options, &Keyword.has_key?(repo_options, &1)) ->
          {:error, ":repo_options cannot set :on_conflict or :conflict_target"}

        not is_nil(prefix) and Keyword.get(repo_options, :prefix, prefix) != prefix ->
          {:error, "the repository prefix must match the schema prefix"}

        true ->
          :ok
      end
    end

    defp repo_options(opts), do: Keyword.get(opts, :repo_options, [])

    defp write_token, do: :crypto.strong_rand_bytes(16)

    defp reject_outer_transaction(repo) do
      if function_exported?(repo, :in_transaction?, 0) and repo.in_transaction?(),
        do: {:error, {:rejected, :ecto_outer_transaction}},
        else: :ok
    end

    defp protect_operation(fun) do
      fun.()
    rescue
      error -> {:error, ecto_failure(:error, error)}
    catch
      kind, reason -> {:error, ecto_failure(kind, reason)}
    end

    defp protect_write(repo, fun) do
      with :ok <- reject_outer_transaction(repo), do: protect_write(fun)
    end

    defp protect_write(fun) do
      fun.()
    rescue
      error ->
        if statement_never_ran?(error),
          do: {:error, {:rejected, ecto_failure(:error, error)}},
          else: {:error, {:indeterminate, ecto_failure(:error, error)}}
    catch
      kind, reason -> {:error, {:indeterminate, ecto_failure(kind, reason)}}
    end

    # The database refused to plan the statement, so nothing was written. Every
    # other failure, including a lost connection, stays indeterminate.
    defp statement_never_ran?(%{__struct__: Exqlite.Error, message: "no such table" <> _}),
      do: true

    defp statement_never_ran?(%{__struct__: Exqlite.Error, message: "no such column" <> _}),
      do: true

    defp statement_never_ran?(%{__struct__: Postgrex.Error, postgres: %{code: code}}),
      do: code in [:undefined_table, :undefined_column]

    defp statement_never_ran?(_error), do: false

    defp ecto_failure(:error, error) do
      {:ecto, error.__struct__, Exception.message(error)}
    end

    defp ecto_failure(kind, reason), do: {:ecto, kind, reason}

    defp validate_options!(opts) do
      case validate_options(opts) do
        :ok -> :ok
        {:error, reason} -> raise ArgumentError, "Jido.Persistence.Ecto #{reason}"
      end
    end
  end
end

defmodule Jido.Persistence.Ecto do
  @moduledoc """
  Ecto SQL persistence adapter for Agents, Durable executions and binary records.

  The Agent backend stores one current row per address in `jido_agents`.
  Its schema is `Jido.Persistence.Ecto.Agent`. A custom byte table named
  `my_records` uses `my_records_agents` in the same repository prefix.
  Use `Jido.Persistence.Ecto.Agent.table_name/2` to resolve custom names.

  Select `execution_layout: :native` on a fresh namespace to store direct
  Durable executions and Agent Flow Turns in five SQL tables. The execution
  row holds the identity and last checkpoint status. Checkpoints, facts,
  waits and tool receipts refer to that row by run ID. Use
  `Jido.Persistence.Ecto.Execution.tables/2` to resolve their names.
  One transaction updates the execution and inserts a checkpoint and its
  facts and waits. Leave foreign keys enabled for cascading deletion.

  Other records use the `Jido.Persistence.Store` byte contract. The required
  `:repo` option selects a running Ecto repository. The optional `:schema` defaults to
  `Jido.Persistence.Ecto.Record`. The optional `:repo_options` keyword list is
  sent to repository calls and can contain options such as `:prefix` and
  `:timeout`.

  The byte schema must use `:key` as its single `:binary` primary key. It must also
  have `:value` and `:write_token` fields of type `:binary`. It must have no
  other stored fields. The database must enforce `NOT NULL` for all three
  columns. The adapter supports PostgreSQL and SQLite Ecto adapters.

  The repository database role needs select, insert and update access to
  the Agent and byte tables and delete access to the byte store. For native
  execution storage, grant select and insert on all five tables and update
  and delete on the execution table. Only Jido should write these tables.
  A trigger or rule that hides a row, suppresses a write or
  changes stored values can invalidate the compare-and-swap (CAS) result.

  Compare-and-swap uses one `INSERT` for an absent expected value or one
  conditional `UPDATE` for an Agent token or expected bytes. Each statement
  checks its own condition. Database or connection failures during CAS have an
  indeterminate result. The exception is a missing table or column on SQLite or
  Postgres, which the database refuses before it runs the statement. That result
  is `{:error, {:rejected, reason}}`.

  Ecto SQL is an optional dependency. Add `:ecto_sql` and the database driver
  to the host application. The adapter reports invalid configuration when Ecto
  SQL was not present while Jido compiled.

  The host application must create the required tables before starting
  Jido. Call the versioned helper from the host migration. Use version 2
  for Agent and byte tables or version 3 to include the execution tables.

      defmodule MyApp.Repo.Migrations.CreateJidoPersistenceRecords do
        use Ecto.Migration

        def up, do: Jido.Persistence.Ecto.Migration.up(version: 3)
        def down, do: Jido.Persistence.Ecto.Migration.down(version: 3)
      end

  The helper supports the default schema on PostgreSQL and SQLite. Always pin
  its version in the host migration. Use `:table` with a matching custom
  schema and `:prefix` with a matching repository prefix.

  To add the five tables to a version 2 database, use a new migration
  with `from: 2, version: 3` in both callbacks. This does not copy data.
  To opt in, set `persistence: [store: {Jido.Persistence.Ecto, repo: MyApp.Repo},
  execution_layout: :native]` and select an unused namespace.

  The default profile keeps binary execution records.

      use Jido,
        otp_app: :my_app,
        persistence: {Jido.Persistence.Ecto, repo: MyApp.Repo}

  Use `repo_options: [prefix: "tenant"]` for an Ecto query prefix. To use a
  different table, supply a custom Ecto schema that has the exact required
  fields and set it with `:schema`. If the schema declares a prefix, any
  explicit repository prefix must match it.
  """

  @behaviour Jido.Persistence.Store

  @implementation Jido.Persistence.Ecto.Implementation
  @unavailable "requires the optional :ecto_sql dependency at compile time"

  @impl true
  def validate_options(opts) do
    case Code.ensure_loaded(@implementation) do
      {:module, implementation} -> implementation.validate_options(opts)
      {:error, _reason} -> {:error, @unavailable}
    end
  end

  @impl true
  def get(key, opts) when is_binary(key) and is_list(opts),
    do: call_or_unavailable!(:get, [key, opts])

  @doc false
  @spec execution(keyword(), binary() | nil, :read | :write, term()) :: :ok | {:ok, term()} | {:error, term()}
  def execution(opts, key, operation, request),
    do: call_or_unavailable!(:execution, [opts, key, operation, request])

  @doc false
  @spec discover_executions(keyword(), map()) :: {:ok, [map()]} | {:error, term()}
  def discover_executions(opts, page),
    do: call_or_unavailable!(:discover_executions, [opts, page])

  @doc false
  @spec read_agent_row(binary(), keyword()) :: {:ok, struct()} | {:error, term()}
  def read_agent_row(key, opts), do: call_or_unavailable!(:read_agent_row, [key, opts])

  @doc false
  @spec write_agent_row(binary(), :not_found | {:token, binary()} | term(), map(), keyword()) :: :ok | {:error, term()}
  def write_agent_row(key, condition, fields, opts),
    do: call_or_unavailable!(:write_agent_row, [key, condition, fields, opts])

  @doc false
  @spec read_range(binary(), binary(), keyword(), :values | :checkpoints | :layout) ::
          {:ok, [{binary(), binary()} | {binary(), binary(), binary()}]} | {:error, term()}
  def read_range(first, last, opts, mode \\ :values) when is_binary(first) and is_binary(last) and is_list(opts),
    do: call_or_unavailable!(:read_range, [first, last, opts, mode])

  @doc false
  @spec claim_execution(binary(), binary(), binary(), binary(), keyword()) :: :ok | {:error, term()}
  def claim_execution(key, value, token, index, opts) do
    Jido.Persistence.Store.conditional_write(__MODULE__, fn ->
      call_or_unavailable!(:claim_execution, [key, value, token, index, opts])
    end)
  end

  @doc false
  @spec append_checkpoint(binary(), binary(), binary(), {binary(), binary(), binary()}, keyword()) ::
          :ok | {:error, term()}
  def append_checkpoint(key, value, token, guard, opts) do
    Jido.Persistence.Store.conditional_write(__MODULE__, fn ->
      call_or_unavailable!(:append_checkpoint, [key, value, token, guard, opts])
    end)
  end

  @impl true
  def put(key, value, opts) when is_binary(key) and is_binary(value) and is_list(opts),
    do: call_or_unavailable!(:put, [key, value, opts])

  @impl true
  def compare_and_swap(key, expected, value, opts)
      when is_binary(key) and (expected == :not_found or is_binary(expected)) and
             is_binary(value) and is_list(opts),
      do: call_or_unavailable!(:compare_and_swap, [key, expected, value, opts])

  @doc false
  @spec delete_checkpoints(binary(), keyword(), binary() | nil) :: :ok | {:error, term()}
  def delete_checkpoints(key, opts, expected \\ nil) when is_binary(key) and is_list(opts),
    do: call_or_unavailable!(:delete_checkpoints, [key, opts, expected])

  @impl true
  def delete(key, opts) when is_binary(key) and is_list(opts),
    do: call_or_unavailable!(:delete, [key, opts])

  defp call_or_unavailable!(function, arguments) do
    if Code.ensure_loaded?(@implementation) do
      apply(@implementation, function, arguments)
    else
      raise ArgumentError, "Jido.Persistence.Ecto #{@unavailable}"
    end
  end
end
