defmodule Jido.PublicAPI.ClusterTest do
  use Plumbline.APICase, async: true

  public_api Jido.Cluster.InstanceManager do
    @function call: 3
    @spec call(manager(), String.t(), Jido.Signal.t(), keyword() | timeout()) ::
            {:error, term()} | {:ok, Jido.AgentServer.TurnResult.t()}
    @spec cast(manager(), String.t(), Jido.Signal.t()) :: :ok | {:error, term()}
    @spec child_spec(keyword()) :: Supervisor.child_spec()
    @spec create(manager(), String.t(), module()) :: {:error, term()} | {:ok, Jido.Agent.Address.t()}
    @spec get(manager(), String.t()) :: {:error, term()} | {:ok, pid()}
    @spec options(manager()) :: keyword() | {:error, term()}
    @spec owner_node(manager(), String.t()) :: node() | {:error, term()}
    @spec reconfigure(manager(), pos_integer(), [node()]) :: {:error, term()} | {:ok, [String.t()]}
    @spec start_link(keyword()) :: GenServer.on_start()
    @spec stats(manager()) :: {:error, term()} | {:ok, map()}
    @spec stop(manager(), String.t()) :: :ok | {:error, term()}
    @spec topology(manager()) :: {:error, term()} | {:ok, pos_integer(), [node()]}
    @spec whereis(manager(), String.t()) :: {:error, term()} | {:ok, pid()}
    @type manager() :: atom() | pid()
  end

  public_api Jido.Cluster.Topology do
    @spec owner_node(String.t(), String.t(), [node()]) :: nil | node()
  end
end
