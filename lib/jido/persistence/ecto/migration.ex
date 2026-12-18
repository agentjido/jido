if Code.ensure_loaded?(Ecto.Migration) do
  defmodule Jido.Persistence.Ecto.Migration do
    @moduledoc """
    Creates and removes the Ecto persistence tables.

    Version 1 creates the byte store. Version 2 creates both the byte store
    and the Agent table. It does not convert existing records.

    The host application owns the migration file and calls this helper from
    `up/0` and `down/0`. Always pin `:version` in that file so a later Jido
    release cannot change an old migration.

        defmodule MyApp.Repo.Migrations.CreateJidoPersistenceRecords do
          use Ecto.Migration

          def up, do: Jido.Persistence.Ecto.Migration.up(version: 2)
          def down, do: Jido.Persistence.Ecto.Migration.down(version: 2)
        end

    For a database with version 1, use `from: 1, version: 2` in both
    callbacks of a new migration. This creates or drops only the Agent table.
    Existing Agent data needs a separate migration before use.

    Use `:table` with a matching custom Ecto schema. Use `:prefix` with the
    same repository prefix that the persistence adapter uses.
    """

    use Ecto.Migration

    @current_version 2
    @options [:prefix, :table, :version, :from]

    @doc "Returns the latest migration version."
    @spec current_version() :: pos_integer()
    def current_version, do: @current_version

    @doc "Runs migrations through the selected version."
    @spec up(keyword()) :: :ok
    def up(opts \\ []) do
      config = options!(opts)

      for version <- (config.from + 1)..config.version do
        migrate_up(version, config)
      end

      :ok
    end

    @doc "Reverses migrations through the selected version."
    @spec down(keyword()) :: :ok
    def down(opts \\ []) do
      config = options!(opts)

      for version <- config.version..(config.from + 1)//-1 do
        migrate_down(version, config)
      end

      :ok
    end

    defp migrate_up(1, config) do
      create table(config.table, table_options(config, primary_key: false)) do
        add(:key, :binary, primary_key: true, null: false)
        add(:value, :binary, null: false)
        add(:write_token, :binary, null: false)
      end
    end

    defp migrate_up(2, config) do
      agents = agent_table(config)

      create table(agents, table_options(config, primary_key: false)) do
        add(:key, :binary, primary_key: true, null: false)
        add(:namespace, :text, null: false)
        add(:partition, :text)
        add(:agent_id, :text, null: false)
        add(:agent_module, :text)
        add(:record_kind, :text, null: false)
        add(:revision, :bigint, null: false)
        add(:agent_revision, :bigint, null: false)
        add(:state, :map)
        add(:state_format, :text)
        add(:turn_id, :text)
        add(:turn_status, :text)
        add(:recovery, :binary, null: false)
        add(:write_token, :binary, null: false)
        add(:inserted_at, :utc_datetime_usec, null: false)
        add(:updated_at, :utc_datetime_usec, null: false)
      end

      create(index(agents, [:namespace, :agent_id, :partition], table_options(config, name: agents <> "_address")))
    end

    defp migrate_down(2, config) do
      drop(table(agent_table(config), table_options(config)))
    end

    defp migrate_down(1, config) do
      drop(table(config.table, table_options(config)))
    end

    defp agent_table(config),
      do: Jido.Persistence.Ecto.Agent.table_name(Atom.to_string(config.table), repo().__adapter__())

    defp options!(opts) when is_list(opts) do
      validate_keys!(opts)

      version = Keyword.get(opts, :version, @current_version)
      from = Keyword.get(opts, :from, 0)
      table = Keyword.get(opts, :table, :jido_persistence_records)
      prefix = Keyword.get(opts, :prefix)

      unless version in 1..@current_version do
        raise ArgumentError,
              "migration version must be between 1 and #{@current_version}, got: #{inspect(version)}"
      end

      unless is_integer(from) and from >= 0 and from < version do
        raise ArgumentError, "migration :from must be a nonnegative version below #{version}"
      end

      unless is_atom(table) and not is_nil(table) do
        raise ArgumentError, "migration table must be a non-nil atom"
      end

      unless is_nil(prefix) or is_binary(prefix) do
        raise ArgumentError, "migration prefix must be a string or nil"
      end

      %{prefix: prefix, table: table, version: version, from: from}
    end

    defp options!(opts),
      do: raise(ArgumentError, "migration options must be a keyword list, got: #{inspect(opts)}")

    defp validate_keys!(opts) do
      unless Keyword.keyword?(opts) do
        raise ArgumentError, "migration options must be a keyword list"
      end

      case Keyword.keys(opts) -- @options do
        [] -> :ok
        unknown -> raise ArgumentError, "unknown migration options: #{inspect(unknown)}"
      end
    end

    defp table_options(config, opts \\ []) do
      if config.prefix, do: Keyword.put(opts, :prefix, config.prefix), else: opts
    end
  end
end
