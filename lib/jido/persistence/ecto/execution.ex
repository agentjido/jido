if Code.ensure_loaded?(Ecto.Schema) do
  defmodule Jido.Persistence.Ecto.Execution do
    @moduledoc """
    One Durable execution or Agent Flow Turn. The status describes the last
    checkpoint. Use `Jido.Durable.status/2` for live activity. Only Jido writes
    these tables. The run ID changes when an execution ID is reused.
    """
    use Ecto.Schema

    @type t() :: %__MODULE__{
            __meta__: Ecto.Schema.Metadata.t(),
            run_id: binary() | nil,
            key: binary() | nil,
            namespace: String.t() | nil,
            execution_id: String.t() | nil,
            execution_kind: String.t() | nil,
            partition: String.t() | nil,
            agent_id: String.t() | nil,
            flow_module: String.t() | nil,
            flow_fingerprint: String.t() | nil,
            revision: integer() | nil,
            write_token: binary() | nil,
            status: String.t() | nil,
            next_wake_at: integer() | nil,
            input: map() | nil,
            recovery: binary() | nil,
            digest: binary() | nil,
            result: map() | nil,
            error: String.t() | nil,
            completed_at: DateTime.t() | nil,
            inserted_at: DateTime.t() | nil,
            updated_at: DateTime.t() | nil
          }

    @primary_key {:run_id, :binary, autogenerate: false}
    schema "jido_executions" do
      field(:key, :binary)
      field(:namespace, :string)
      field(:execution_id, :string)
      field(:execution_kind, :string)
      field(:partition, :string)
      field(:agent_id, :string)
      field(:flow_module, :string)
      field(:flow_fingerprint, :string)
      field(:revision, :integer)
      field(:write_token, :binary, redact: true)
      field(:status, :string)
      field(:next_wake_at, :integer)
      field(:input, :map, redact: true)
      field(:recovery, :binary, redact: true)
      field(:digest, :binary, redact: true)
      field(:result, :map, redact: true)
      field(:error, :string, redact: true)
      field(:completed_at, :utc_datetime_usec)
      timestamps(type: :utc_datetime_usec)
    end

    # Custom stores have disjoint names, including "jido". Leave space for
    # Postgres indexes and constraints even for long byte table names.
    @doc "Returns the five table names for a byte table and repository adapter."
    @spec tables(String.t(), module()) :: map()
    def tables(source, adapter) do
      name = if adapter == Ecto.Adapters.SQLite3, do: String.downcase(source, :ascii), else: source
      base = if name == "jido_persistence_records", do: "jido", else: custom_base(name)

      %{
        executions: base <> "_executions",
        checkpoints: base <> "_execution_checkpoints",
        facts: base <> "_execution_facts",
        waits: base <> "_execution_waits",
        receipts: base <> "_execution_tool_receipts"
      }
    end

    defp custom_base(name) do
      digest = :crypto.hash(:sha256, name) |> Base.encode16(case: :lower)
      "j_" <> binary_part(digest, 0, 22)
    end
  end

  defmodule Jido.Persistence.Ecto.ExecutionCheckpoint do
    @moduledoc false
    use Ecto.Schema

    @type t() :: %__MODULE__{
            __meta__: Ecto.Schema.Metadata.t(),
            run_id: binary() | nil,
            revision: integer() | nil,
            write_token: binary() | nil,
            event_count: integer() | nil,
            events: binary() | nil,
            digest: binary() | nil,
            inserted_at: DateTime.t() | nil
          }

    @primary_key false
    schema "jido_execution_checkpoints" do
      field(:run_id, :binary, primary_key: true)
      field(:revision, :integer, primary_key: true)
      field(:write_token, :binary, redact: true)
      field(:event_count, :integer)
      field(:events, :binary, redact: true)
      field(:digest, :binary, redact: true)
      field(:inserted_at, :utc_datetime_usec)
    end
  end

  defmodule Jido.Persistence.Ecto.ExecutionFact do
    @moduledoc false
    use Ecto.Schema

    @type t() :: %__MODULE__{
            __meta__: Ecto.Schema.Metadata.t(),
            run_id: binary() | nil,
            fact_hash: binary() | nil,
            revision: integer() | nil,
            step_name: String.t() | nil,
            value: map() | nil,
            recovery: binary() | nil,
            digest: binary() | nil
          }

    @primary_key false
    schema "jido_execution_facts" do
      field(:run_id, :binary, primary_key: true)
      field(:fact_hash, :binary, primary_key: true)
      field(:revision, :integer)
      field(:step_name, :string)
      field(:value, :map, redact: true)
      field(:recovery, :binary, redact: true)
      field(:digest, :binary, redact: true)
    end
  end

  defmodule Jido.Persistence.Ecto.ExecutionWait do
    @moduledoc false
    use Ecto.Schema

    @type t() :: %__MODULE__{
            __meta__: Ecto.Schema.Metadata.t(),
            run_id: binary() | nil,
            fact_hash: binary() | nil,
            revision: integer() | nil,
            wait_id: String.t() | nil,
            kind: String.t() | nil,
            deadline: integer() | nil,
            signal_id: String.t() | nil,
            accepted_at: integer() | nil,
            value: map() | nil,
            recovery: binary() | nil,
            digest: binary() | nil
          }

    @primary_key false
    schema "jido_execution_waits" do
      field(:run_id, :binary, primary_key: true)
      field(:fact_hash, :binary, primary_key: true)
      field(:revision, :integer)
      field(:wait_id, :string)
      field(:kind, :string)
      field(:deadline, :integer)
      field(:signal_id, :string)
      field(:accepted_at, :integer)
      field(:value, :map, redact: true)
      field(:recovery, :binary, redact: true)
      field(:digest, :binary, redact: true)
    end
  end

  defmodule Jido.Persistence.Ecto.ExecutionToolReceipt do
    @moduledoc false
    use Ecto.Schema

    @type t() :: %__MODULE__{
            __meta__: Ecto.Schema.Metadata.t(),
            run_id: binary() | nil,
            slot: binary() | nil,
            signature: binary() | nil,
            result: map() | nil,
            recovery: binary() | nil,
            digest: binary() | nil,
            inserted_at: DateTime.t() | nil
          }

    @primary_key false
    schema "jido_execution_tool_receipts" do
      field(:run_id, :binary, primary_key: true)
      field(:slot, :binary, primary_key: true)
      field(:signature, :binary)
      field(:result, :map, redact: true)
      field(:recovery, :binary, redact: true)
      field(:digest, :binary, redact: true)
      field(:inserted_at, :utc_datetime_usec)
    end
  end
end
