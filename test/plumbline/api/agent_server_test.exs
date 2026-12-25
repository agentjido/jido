# credo:disable-for-this-file Credo.Check.Warning.SpecWithStruct
defmodule Jido.PublicAPI.AgentServerTest do
  use Plumbline.APICase, async: true

  public_api Jido.AgentServer do
    @function await: 1
    @function await_ready: 1
    @function call: 2
    @function cancel_turn: 2
    @function cast: 2
    @function quiesce: 1
    @function remove_topology_member: 3
    @function resume: 1
    @function snapshot: 1
    @function status: 1
    @function stop: 1
    @function stop: 2
    @function submit: 2
    @spec abandon(Jido.AgentServer.Pending.t()) :: :ok | {:error, term()}
    @spec await(Jido.AgentServer.Pending.t(), timeout()) ::
            {:error, term()} | {:ok, Jido.AgentServer.TurnResult.t()}
    @spec await_ready(server(), timeout()) :: :ok | {:error, term()}
    @spec call(server(), Jido.Signal.t(), keyword() | timeout()) ::
            {:error, term()} | {:ok, Jido.AgentServer.TurnResult.t()}
    @spec cancel_turn(server(), String.t(), timeout()) :: :ok | {:error, term()}
    @spec cast(server(), Jido.Signal.t(), keyword()) :: :ok | {:error, term()}
    @spec child_spec(keyword()) :: Supervisor.child_spec()
    @spec quiesce(server(), keyword()) :: {:error, term()} | {:ok, Jido.AgentServer.Status.t()}
    @spec remove_topology_member(server(), atom(), pos_integer(), keyword()) :: :ok | {:error, term()}
    @spec resume(server(), timeout()) :: {:error, term()} | {:ok, Jido.AgentServer.Status.t()}
    @spec snapshot(server(), timeout()) :: Jido.AgentServer.Snapshot.t() | {:error, term()}
    @spec status(server(), timeout()) :: Jido.AgentServer.Status.t() | {:error, term()}
    @spec stop(server(), term(), timeout()) :: {:error, term()} | {:ok, Jido.AgentServer.Snapshot.t()}
    @spec submit(server(), Jido.Signal.t(), keyword()) ::
            Jido.AgentServer.Pending.t() | {:error, term()}
    @type server() :: :gen_statem.server_ref()
  end

  public_api Jido.AgentServer.Command do
    @function new: 2
    @spec new(Jido.Agent.instance(), Jido.Signal.t(), map()) :: {:error, Exception.t()} | {:ok, t()}
    @spec validate(term()) :: {:error, Exception.t()} | {:ok, t()}
    @struct agent: :required, context: :optional, plugin_inputs: :optional, signal: :required
    @type t() :: %Jido.AgentServer.Command{
            agent: Jido.Agent.instance(),
            context: map(),
            plugin_inputs: %{optional(module()) => Jido.Plugin.Input.t()},
            signal: Jido.Signal.t()
          }
  end

  public_api Jido.AgentServer.Pending do
    @struct request_id: :required, turn_id: :required
    @type t() :: %Jido.AgentServer.Pending{request_id: String.t(), turn_id: String.t()}
  end

  public_api Jido.AgentServer.Plugin do
    @function state: 1
    @spec state(Jido.Plugin.Init.t(), timeout()) :: {:error, term()} | {:ok, term()}
  end

  public_api Jido.AgentServer.Snapshot do
    @struct agent: :required,
            agent_activation_id: :required,
            agent_address: :required,
            agent_revision: :required,
            durability: :required,
            persistence_revision: :required
    @type t() :: %Jido.AgentServer.Snapshot{
            agent: Jido.Agent.t(),
            agent_activation_id: String.t(),
            agent_address: Jido.Agent.Address.t(),
            agent_revision: non_neg_integer(),
            durability: :durable | :memory,
            persistence_revision: nil | non_neg_integer()
          }
  end

  public_api Jido.AgentServer.Status do
    @struct active_turn_id: :optional,
            admission: :required,
            agent_activation_id: :required,
            agent_address: :required,
            agent_revision: :required,
            durability: :required,
            effects: :optional,
            last_outcome: :optional,
            lifecycle: :required,
            persistence_revision: :required,
            queue_depth: :required,
            ready?: :required,
            residency: :required,
            topology_handoffs: :optional,
            waits: :optional,
            work_state: :required
    @type lifecycle() :: :alive | :deleted
    @type residency() :: :activating | :active | :passivated | :passivating
    @type t() :: %Jido.AgentServer.Status{
            active_turn_id: String.t() | nil,
            admission: :blocked | :open | :quiesced | :quiescing,
            agent_activation_id: String.t() | nil,
            agent_address: Jido.Agent.Address.t(),
            agent_revision: non_neg_integer(),
            durability: :durable | :memory,
            effects: :none | :pending,
            last_outcome: map() | nil,
            lifecycle: lifecycle(),
            persistence_revision: nil | non_neg_integer(),
            queue_depth: non_neg_integer(),
            ready?: boolean(),
            residency: residency(),
            topology_handoffs:
              %{
                pending: non_neg_integer(),
                oldest_age_ms: nil | non_neg_integer(),
                last_failure: atom() | nil
              }
              | nil,
            waits: [Jido.Exec.Wait.t()],
            work_state: work_state()
          }
    @type work_state() :: :faulted | :idle | :running | :waiting
  end

  public_api Jido.AgentServer.TurnResult do
    @struct agent_activation_id: :required,
            agent_address: :required,
            agent_revision: :required,
            completed_at: :optional,
            durability: :required,
            effects: :optional,
            error: :optional,
            persistence_revision: :required,
            reply: :optional,
            status: :required,
            turn_id: :required,
            waits: :optional
    @type durability() :: :durable | :memory | :unknown
    @type status() :: :cancelled | :committed | :failed | :timed_out | :uncertain | :waiting
    @type t() :: %Jido.AgentServer.TurnResult{
            agent_activation_id: String.t(),
            agent_address: Jido.Agent.Address.t(),
            agent_revision: non_neg_integer(),
            completed_at: nil | non_neg_integer(),
            durability: durability(),
            effects: :none | :pending,
            error: nil | term(),
            persistence_revision: nil | non_neg_integer(),
            reply: Jido.Signal.t() | nil,
            status: status(),
            turn_id: String.t(),
            waits: [Jido.Exec.Wait.t()]
          }
  end
end
