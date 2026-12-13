defmodule Jido.Examples.DistributedAgents.DistributedFlow.RemoteExecutor do
  @moduledoc """
  Run a branch on a trusted peer. A configured fallback is safe only for work
  that can run twice. A lost reply does not prove that the Action did no work.
  """
  @behaviour Runic.Runner.Executor
  alias Runic.Runner.Executor.Task, as: LocalTask

  @impl true
  def init(opts) do
    {:ok, local} = LocalTask.init(opts)
    {:ok, %{local: local, host: Keyword.fetch!(opts, :host), fallback: opts[:fallback]}}
  end

  @impl true
  def dispatch(work, _opts, state) do
    # Runic sees one handle. Keep the other completed branch in the same graph.
    run = fn -> execute(work, state.host, state.fallback) end
    {handle, local} = LocalTask.dispatch(run, [], state.local)
    {handle, %{state | local: local}}
  end

  @impl true
  def release(handle, state), do: %{state | local: LocalTask.release(handle, state.local)}

  @impl true
  def cleanup(state), do: LocalTask.cleanup(state.local)

  defp execute(work, host, fallback) do
    case attempt(work, host) do
      {:ok, result} ->
        result

      {:exit, reason} when reason in [:killed, :noconnection] and not is_nil(fallback) ->
        execute(work, fallback, nil)

      {:exit, reason} ->
        exit(reason)
    end
  end

  defp attempt(work, host) do
    task = Task.Supervisor.async_nolink({Jido.Exec.TaskSupervisor, host}, work)
    Task.yield(task, 5_000) || Task.shutdown(task, :brutal_kill) || {:exit, :timeout}
  catch
    :exit, {{:nodedown, ^host}, _} -> {:exit, :noconnection}
  end
end
