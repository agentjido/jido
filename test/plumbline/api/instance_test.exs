defmodule Jido.PublicAPI.InstanceTest do
  use Plumbline.APICase, async: true

  public_api Jido.Instance.Mesh do
    @function child_spec: 1
    @spec catalogue(pid()) :: {:error, term()} | {:ok, map()}
    @spec check_member(pid(), atom()) :: :ok | {:error, :cluster_unavailable}
    @spec options(pid()) :: keyword() | {:error, term()}
    @spec owner(pid(), Jido.Agent.Address.t()) :: {:error, term()} | {:ok, node(), pos_integer()}
    @spec rank(term(), term(), [node()]) :: [node()]
    @spec reconfigure(pid(), pos_integer(), [node()]) ::
            {:error, term()} | {:ok, [Jido.Agent.Address.t()]}
    @spec register(pid(), Jido.Agent.Address.t()) :: {:error, term()} | {:ok, node(), pos_integer()}
    @spec start_link(keyword()) :: GenServer.on_start()
    @spec stats(pid()) :: {:error, term()} | {:ok, map()}
    @spec topology(pid()) :: {:error, term()} | {:ok, pos_integer(), [node()]}
  end
end
