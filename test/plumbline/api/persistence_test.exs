# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.PersistenceTest do
  use Plumbline.APICase, async: true

  public_api Jido.Persistence do
    @function delete_agent: 3
    @function load_agent: 3
    @function load_agent_with_revision: 3
    @function restore: 1
    @function save_agent: 2
    @function snapshot: 1
    @function upgrade: 2
    @function upgrade_agent: 4
    @spec delete_agent(adapter_config() | atom(), module(), String.t(), keyword()) ::
            :ok | {:error, term()}
    @spec load_agent(adapter_config() | atom(), module(), String.t(), keyword()) ::
            {:error, term()} | {:ok, Jido.Agent.t()}
    @spec load_agent_with_revision(adapter_config() | atom(), module(), String.t(), keyword()) ::
            {:error, term()} | {:ok, Jido.Agent.t(), non_neg_integer()}
    @spec resolve_config(:inherit | adapter_config(), atom() | nil) ::
            {:error, term()} | {:ok, Jido.Persistence.Config.t() | nil}
    @spec restore(snapshot(), keyword()) :: {:error, term()} | {:ok, Jido.Agent.t()}
    @spec save_agent(adapter_config() | atom(), Jido.Agent.t(), keyword()) :: :ok | {:error, term()}
    @spec snapshot(Jido.Agent.t(), keyword()) :: {:error, term()} | {:ok, snapshot()}
    @spec upgrade(snapshot(), term(), keyword()) :: {:error, term()} | {:ok, Jido.Agent.t()}
    @spec upgrade_agent(adapter_config() | atom(), module(), String.t(), term(), keyword()) ::
            {:error, term()} | {:ok, Jido.Agent.t(), non_neg_integer()}
    @type adapter_config() ::
            Jido.Persistence.Config.t() | false | keyword() | module() | nil | {module(), keyword()}
    @type snapshot() :: %{
            format: pos_integer(),
            agent: Jido.Agent.t(),
            references: %{required(module()) => binary()},
            state_format: :custom | :default
          }
  end

  public_api Jido.Persistence.Bedrock do
  end

  public_api Jido.Persistence.Codec do
    @callback decode(binary(), keyword()) :: {:error, term()} | {:ok, term()}
    @callback encode(term()) :: {:error, term()} | {:ok, binary()}
    @callback id() :: nonempty_binary()
    @callback version() :: pos_integer()
    @spec open(module()) :: {:error, term()} | {:ok, module()}
  end

  public_api Jido.Persistence.Codec.JSON do
  end

  public_api Jido.Persistence.Codec.Term do
  end

  public_api Jido.Persistence.Config do
    @function decode: 2
    @spec decode(t(), binary(), keyword()) :: {:error, term()} | {:ok, term()}
    @spec encode(t(), term()) :: {:error, term()} | {:ok, binary()}
    @spec normalize(term()) :: nil | t()
    @spec open(term()) :: {:error, term()} | {:ok, nil | t()}
    @struct codec: :required,
            direct_execution_layout: :optional,
            execution_compression: :optional,
            execution_layout: :optional,
            store: :required
    @type t() :: %Jido.Persistence.Config{
            codec: module(),
            direct_execution_layout: :packed | :separate,
            execution_compression: boolean(),
            execution_layout: :binary | :native,
            store: Jido.Persistence.Store.config()
          }
  end

  public_api Jido.Persistence.ETS do
    @spec child_spec(keyword()) :: Supervisor.child_spec()
  end

  public_api Jido.Persistence.Ecto do
  end

  public_api Jido.Persistence.Ecto.Agent do
    @spec table_name(String.t(), module()) :: String.t()
    @struct __meta__: :optional,
            agent_id: :optional,
            agent_module: :optional,
            agent_revision: :optional,
            inserted_at: :optional,
            key: :optional,
            namespace: :optional,
            partition: :optional,
            record_kind: :optional,
            recovery: :optional,
            revision: :optional,
            state: :optional,
            state_format: :optional,
            turn_id: :optional,
            turn_status: :optional,
            updated_at: :optional,
            write_token: :optional
    @type t() :: %Jido.Persistence.Ecto.Agent{
            __meta__: Ecto.Schema.Metadata.t(),
            agent_id: String.t() | nil,
            agent_module: String.t() | nil,
            agent_revision: integer() | nil,
            inserted_at: DateTime.t() | nil,
            key: binary() | nil,
            namespace: String.t() | nil,
            partition: String.t() | nil,
            record_kind: String.t() | nil,
            recovery: binary() | nil,
            revision: integer() | nil,
            state: map() | nil,
            state_format: String.t() | nil,
            turn_id: String.t() | nil,
            turn_status: String.t() | nil,
            updated_at: DateTime.t() | nil,
            write_token: binary() | nil
          }
  end

  public_api Jido.Persistence.Ecto.Execution do
    @spec tables(String.t(), module()) :: map()
    @struct __meta__: :optional,
            agent_id: :optional,
            completed_at: :optional,
            digest: :optional,
            error: :optional,
            execution_id: :optional,
            execution_kind: :optional,
            flow_fingerprint: :optional,
            flow_module: :optional,
            input: :optional,
            inserted_at: :optional,
            key: :optional,
            namespace: :optional,
            next_wake_at: :optional,
            partition: :optional,
            recovery: :optional,
            result: :optional,
            revision: :optional,
            run_id: :optional,
            status: :optional,
            updated_at: :optional,
            write_token: :optional
    @type t() :: %Jido.Persistence.Ecto.Execution{
            __meta__: Ecto.Schema.Metadata.t(),
            agent_id: String.t() | nil,
            completed_at: DateTime.t() | nil,
            digest: binary() | nil,
            error: String.t() | nil,
            execution_id: String.t() | nil,
            execution_kind: String.t() | nil,
            flow_fingerprint: String.t() | nil,
            flow_module: String.t() | nil,
            input: map() | nil,
            inserted_at: DateTime.t() | nil,
            key: binary() | nil,
            namespace: String.t() | nil,
            next_wake_at: integer() | nil,
            partition: String.t() | nil,
            recovery: binary() | nil,
            result: map() | nil,
            revision: integer() | nil,
            run_id: binary() | nil,
            status: String.t() | nil,
            updated_at: DateTime.t() | nil,
            write_token: binary() | nil
          }
  end

  public_api Jido.Persistence.Ecto.Migration do
    @function down: 0
    @function up: 0
    @spec current_version() :: pos_integer()
    @spec down(keyword()) :: :ok
    @spec up(keyword()) :: :ok
  end

  public_api Jido.Persistence.Ecto.Record do
    @struct __meta__: :optional, key: :optional, value: :optional, write_token: :optional
    @type t() :: %Jido.Persistence.Ecto.Record{
            __meta__: Ecto.Schema.Metadata.t(),
            key: binary() | nil,
            value: binary() | nil,
            write_token: binary() | nil
          }
  end

  public_api Jido.Persistence.File do
  end

  public_api Jido.Persistence.Inspector do
    @function export_jsonl: 3
    @function read: 2
    @spec export_jsonl(Jido.Persistence.Config.t(), binary(), term(), keyword()) ::
            {:error, term()} | {:ok, non_neg_integer()}
    @spec json_line(binary(), term()) :: {:error, term()} | {:ok, binary()}
    @spec read(Jido.Persistence.Config.t(), binary(), keyword()) :: {:error, term()} | {:ok, term()}
    @spec redact(term()) :: term()
  end

  public_api Jido.Persistence.Mnesia do
  end

  public_api Jido.Persistence.Plugin do
  end

  public_api Jido.Persistence.Redis do
  end

  public_api Jido.Persistence.S3 do
  end

  public_api Jido.Persistence.Store do
    @callback commit_with({module(), term()}, (-> :ok | {:error, term()}), options()) ::
                :ok | {:error, term()}
    @callback compare_and_swap(key(), condition(), value(), options()) :: :ok | {:error, term()}
    @callback delete(key(), options()) :: :ok | {:error, term()}
    @callback get(key(), options()) :: {:error, term()} | {:ok, value(), token()} | {:ok, value()}
    @callback put(key(), value(), options()) :: :ok | {:error, term()}
    @callback scan(binary(), cursor(), pos_integer(), options()) ::
                {:error, term()} | {:ok, [{key(), value()}], cursor()}
    @callback validate_options(options()) :: :ok | {:error, term()}
    @function scan: 2
    @optional_callbacks commit_with: 3
    @optional_callbacks put: 3
    @optional_callbacks scan: 4
    @spec compare_and_swap(config(), binary(), condition(), binary()) :: :ok | {:error, term()}
    @spec delete(config(), binary()) :: :ok | {:error, term()}
    @spec open(declaration()) :: {:error, term()} | {:ok, config()}
    @spec read(config(), binary()) :: {:error, term()} | {:ok, binary(), condition()}
    @spec scan(config(), binary(), keyword()) ::
            {:error, term()} | {:ok, [{binary(), binary()}], cursor()}
    @type condition() :: :not_found | value() | {:token, token()}
    @type config() :: {module(), keyword()}
    @type cursor() :: binary() | nil
    @type declaration() :: config() | false | module() | nil
    @type key() :: binary()
    @type options() :: keyword()
    @type token() :: nonempty_binary()
    @type value() :: binary()
  end
end
