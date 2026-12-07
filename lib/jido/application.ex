defmodule Jido.Application do
  @moduledoc false

  use Application

  @impl Application
  def start(_type, _args) do
    children = [
      Jido.AgentServer.RegistrationGuard.registry_child_spec(keys: :unique, name: Jido.GlobalRegistry),
      {Task.Supervisor, name: Jido.Exec.TaskSupervisor, max_children: Application.get_env(:jido, :max_exec_runs, 64)},
      Jido.Catalog.Discovery
    ]

    with {:ok, supervisor} <- Supervisor.start_link(children, strategy: :one_for_one, name: Jido.Supervisor) do
      Jido.Telemetry.attach_default_handler()
      {:ok, supervisor}
    end
  end

  @impl Application
  def stop(_state), do: Jido.Telemetry.detach_default_handler()
end
