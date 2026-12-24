defmodule Jido.AgentServer.ActivationHandle do
  @moduledoc false

  @typep name :: pid() | {:worker, :ets.tid()}

  @doc false
  @spec via(pid() | :ets.tid()) :: {:via, __MODULE__, name()}
  def via(activation) when is_pid(activation), do: {:via, __MODULE__, activation}
  def via(state), do: {:via, __MODULE__, {:worker, state}}

  @doc false
  @spec whereis_name(name()) :: pid() | :undefined
  # The activation waits for its Plugins to exit. A synchronous supervisor
  # call from a final timer delivery would make both sides wait for each other.
  def whereis_name({:worker, state}) do
    case :ets.lookup(state, :worker) do
      [{:worker, pid}] -> if Process.alive?(pid), do: pid, else: :undefined
      [] -> :undefined
    end
  rescue
    ArgumentError -> :undefined
  end

  def whereis_name(activation) when is_pid(activation) do
    Jido.AgentServer.Supervisor.live_worker(activation) || :undefined
  end

  @doc false
  @spec register_name(term(), pid()) :: :no
  def register_name(_activation, _pid), do: :no

  @doc false
  @spec unregister_name(term()) :: :ok
  def unregister_name(_activation), do: :ok

  @doc false
  @spec send(name(), term()) :: term()
  def send(activation, message) do
    case whereis_name(activation) do
      pid when is_pid(pid) -> Kernel.send(pid, message)
      :undefined -> exit({:badarg, {__MODULE__, :send, [activation, message]}})
    end
  end
end
