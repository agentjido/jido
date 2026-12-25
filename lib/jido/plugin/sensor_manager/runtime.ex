defmodule Jido.Plugin.SensorManager.Runtime do
  @moduledoc false

  use Supervisor

  alias Jido.Plugin.Init
  alias Jido.Plugin.SensorManager.Runtime.Controller

  @spec start_link(Init.t()) :: Supervisor.on_start()
  def start_link(%Init{} = init), do: Supervisor.start_link(__MODULE__, init)

  @spec await_ready(Supervisor.supervisor(), timeout()) :: :ok
  def await_ready(runtime, timeout),
    do: GenServer.call(controller(runtime), :await_ready, timeout)

  @spec reconcile(Supervisor.supervisor(), term(), term(), timeout()) :: :ok | {:error, term()}
  def reconcile(runtime, desired, state_version, timeout) do
    GenServer.call(controller(runtime), {:reconcile, desired, state_version}, timeout)
  end

  @doc false
  def sensors(runtime), do: GenServer.call(controller(runtime), :sensors)

  @impl true
  def init(%Init{} = init) do
    children = [
      {DynamicSupervisor, strategy: :one_for_one},
      {Controller, {init, self()}}
    ]

    Supervisor.init(children, strategy: :one_for_all)
  end

  defp controller(runtime) do
    {Controller, pid, :worker, _modules} =
      runtime
      |> Supervisor.which_children()
      |> List.keyfind(Controller, 0)

    pid
  end
end
