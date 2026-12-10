defmodule Jido.Application do
  @moduledoc false

  use Application
  @behaviour Supervisor

  @impl Application
  def start(_type, _args) do
    with {:ok, supervisor} <- Supervisor.start_link(__MODULE__, :ok, name: Jido.Supervisor) do
      Jido.Telemetry.attach_default_handler()
      Jido.Telemetry.AI.attach_model_request_handler()
      {:ok, supervisor}
    end
  end

  @impl Supervisor
  def init(:ok) do
    Jido.AgentServer.Lifecycle.init_start_failures()

    children = [
      Jido.AgentServer.RegistrationGuard.registry_child_spec(keys: :unique, name: Jido.GlobalRegistry),
      {Task.Supervisor, name: Jido.Exec.TaskSupervisor, max_children: Application.get_env(:jido, :max_exec_runs, 64)},
      Jido.Catalog.Discovery
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  @impl Application
  def stop(_state) do
    Jido.Telemetry.AI.detach_model_request_handler()
    Jido.Telemetry.detach_default_handler()
  end
end
