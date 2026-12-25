defmodule Jido.PublicAPI.JidoTest do
  use Plumbline.APICase, async: true

  test "ID lookup is local and Address operations keep their AgentServer result shapes" do
    instance = __MODULE__.Instance
    start_supervised!({Jido, name: instance, namespace: "api/result-shapes"})
    assert {:ok, address} = Jido.agent_address(instance, "worker")
    assert is_nil(Jido.whereis_agent(instance, address.id))
    assert {:error, :not_found} = Jido.resolve_agent(instance, address)

    assert {:ok, pid} = Jido.start_agent(instance, Jido.Test.AgentServer.RuntimeFixtures.RuntimeAgent, id: address.id)
    assert :ok = Jido.AgentServer.await_ready(pid)
    assert ^pid = Jido.whereis_agent(instance, address.id)
    assert {:ok, ^pid} = Jido.resolve_agent(instance, address)
    assert %Jido.AgentServer.Status{} = Jido.status(instance, address)
    assert {:ok, nil} = Jido.agent_ownership(instance, address)

    signal = Jido.Signal.new!("cron.tick", %{}, source: "/test/results")
    assert %Jido.AgentServer.Pending{} = pending = Jido.submit(instance, address, signal)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = Jido.AgentServer.await(pending)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = Jido.call(instance, address, signal)
  end

  public_api Jido do
    @function activate_agent: 2
    @function agent_address: 2
    @function call: 3
    @function cancel_turn: 3
    @function create_agent: 3
    @function delete_agent: 2
    @function list_agents: 1
    @function reconcile_agent: 2
    @function replace_agent: 3
    @function resident_agent_count: 1
    @function start: 0
    @function start_agent: 2
    @function status: 2
    @function stop: 0
    @function stop_agent: 2
    @function submit: 3
    @function thaw: 3
    @function upgrade_agent: 3
    @function whereis_agent: 2
    @macro __using__: 1
    @spec acknowledge_turn_result(atom(), Jido.Agent.Address.t(), String.t()) ::
            :ok | {:error, term()}
    @spec activate_agent(atom(), Jido.Agent.Address.t(), keyword()) ::
            DynamicSupervisor.on_start_child()
    @spec agent_address(atom(), String.t(), keyword()) ::
            {:error, Jido.Error.ValidationError.t()} | {:ok, Jido.Agent.Address.t()}
    @spec agent_ownership(atom(), Jido.Agent.Address.t()) ::
            {:error, term()} | {:ok, Jido.AgentOwnership.t() | nil}
    @spec call(atom(), Jido.Agent.Address.t(), Jido.Signal.t(), keyword() | timeout()) ::
            {:error, term()} | {:ok, Jido.AgentServer.TurnResult.t()}
    @spec cancel_turn(atom(), Jido.Agent.Address.t(), String.t(), timeout()) :: :ok | {:error, term()}
    @spec cast(atom(), Jido.Agent.Address.t(), Jido.Signal.t()) :: :ok | {:error, term()}
    @spec change_cluster_home(
            term(),
            String.t(),
            :not_found | {node(), String.t()},
            {node(), String.t()}
          ) :: :ok | {:error, term()}
    @spec check_cluster_home(term(), String.t(), {node(), String.t()}) :: :ok | {:error, term()}
    @spec create_agent(atom(), Jido.Agent.Address.t(), Jido.Agent.t() | module(), keyword()) ::
            {:error, term()} | {:ok, Jido.Agent.Address.t()}
    @spec delete_agent(atom(), Jido.Agent.Address.t(), keyword()) :: :ok | {:error, term()}
    @spec list_agents(atom(), keyword()) ::
            [{String.t(), pid()}] | {:error, :unavailable | Jido.Error.ValidationError.t()}
    @spec reconcile_agent(atom(), Jido.Agent.Address.t(), keyword()) ::
            DynamicSupervisor.on_start_child() | {:error, term()}
    @spec replace_agent(atom(), Jido.Agent.Address.t(), Jido.Agent.t() | module(), keyword()) ::
            {:error, term()} | {:ok, Jido.Agent.Address.t()}
    @spec resident_agent_count(atom(), keyword()) ::
            non_neg_integer() | {:error, :unavailable | Jido.Error.ValidationError.t()}
    @spec resolve_agent(atom(), Jido.Agent.Address.t()) :: {:error, term()} | {:ok, pid()}
    @spec start(term()) :: {:error, term()} | {:ok, pid()}
    @spec start_agent(atom(), Jido.Agent.t() | module(), keyword()) ::
            DynamicSupervisor.on_start_child()
    @spec start_link(term()) :: Supervisor.on_start()
    @spec status(atom(), Jido.Agent.Address.t(), timeout()) ::
            Jido.AgentServer.Status.t() | {:error, term()}
    @spec stop(atom()) :: :ok
    @spec stop_agent(atom(), Jido.AgentServer.server() | String.t(), keyword()) ::
            :ok | {:error, term()}
    @spec submit(atom(), Jido.Agent.Address.t(), Jido.Signal.t(), keyword()) ::
            Jido.AgentServer.Pending.t() | {:error, term()}
    @spec thaw(atom(), module(), String.t(), keyword()) :: DynamicSupervisor.on_start_child()
    @spec transfer_agent_ownership(atom(), Jido.Agent.Address.t(), Jido.Agent.Address.t(), keyword()) ::
            {:error, term()} | {:ok, Jido.AgentOwnership.t()}
    @spec turn_result(atom(), Jido.Agent.Address.t(), String.t() | {:chain, String.t()}) ::
            {:error, term()} | {:ok, Jido.AgentServer.TurnResult.t()}
    @spec upgrade_agent(atom(), Jido.Agent.Address.t(), term(), keyword()) ::
            {:error, term()} | {:ok, Jido.Agent.Address.t()}
    @spec whereis_agent(atom(), String.t(), keyword()) ::
            nil | pid() | {:error, Jido.Error.ValidationError.t()}
    @type partition() :: term()
  end
end
