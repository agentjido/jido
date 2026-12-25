defmodule Jido.PublicAPI.ClusterTest do
  use Plumbline.APICase, async: true

  public_api Jido.Cluster.InstanceManager do
    @function call: 3
    @spec call(pid(), String.t(), Jido.Signal.t(), keyword() | timeout()) ::
            {:error, term()} | {:ok, Jido.AgentServer.TurnResult.t()}
    @spec child_spec(keyword()) :: Supervisor.child_spec()
    @spec create(pid(), String.t(), module()) :: {:error, term()} | {:ok, Jido.Agent.Address.t()}
    @spec options(pid()) :: keyword() | {:error, term()}
    @spec owner_node(pid(), String.t()) :: node() | {:error, term()}
    @spec reconfigure(pid(), pos_integer(), [node()]) :: {:error, term()} | {:ok, [String.t()]}
    @spec start_link(keyword()) :: GenServer.on_start()
    @spec topology(pid()) :: {:error, term()} | {:ok, pos_integer(), [node()]}
  end

  public_api Jido.Cluster.Topology do
    @spec owner_node(String.t(), String.t(), [node()]) :: nil | node()
  end
end
