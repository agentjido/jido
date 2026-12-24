defmodule Jido.Instance.Mesh.Watch do
  @moduledoc false
  # Stops a participant's resident activations when it loses its Mesh
  # authority. Without the authority no activation can admit work or write,
  # so stopping them frees memory and makes the frozen state visible. Saved
  # records stay in the Store and restore on the next admitted call.
  use GenServer

  alias Jido.Instance.Names

  @retry_ms 1_000

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}}
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    state = %{instance: Keyword.fetch!(opts, :instance), mesh: Keyword.fetch!(opts, :mesh)}
    {:ok, watch(state)}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _, _}, %{ref: ref} = state) do
    stop_activations(state.instance)
    Process.send_after(self(), :watch, @retry_ms)
    {:noreply, %{state | ref: nil}}
  end

  def handle_info(:watch, %{ref: nil} = state), do: {:noreply, watch(state)}
  def handle_info(_message, state), do: {:noreply, state}

  # A monitor on an unreachable node reports :noconnection at once, so the
  # retry keeps the activations stopped until the authority is reachable.
  defp watch(state), do: Map.put(state, :ref, Process.monitor(state.mesh))

  defp stop_activations(instance) do
    supervisor = Names.agent_supervisor(instance)

    for {_, pid, _, _} <- DynamicSupervisor.which_children(supervisor), is_pid(pid) do
      DynamicSupervisor.terminate_child(supervisor, pid)
    end

    :ok
  end
end
