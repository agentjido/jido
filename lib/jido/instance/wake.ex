defmodule Jido.Instance.Wake do
  @moduledoc false

  use GenServer
  require Logger

  alias Jido.Agent.Address
  alias Jido.Instance.Names
  alias Jido.Persistence.WakeStore

  @retry_ms 250
  @max_recovery_retry_ms 5_000

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.fetch!(opts, :name))
  end

  @spec await_ready(atom(), timeout()) ::
          :ok | {:error, :wake_recovery_timeout | :wake_capability_unavailable}
  def await_ready(instance, timeout \\ 5_000) do
    GenServer.call(Names.wake(instance), :await_ready, timeout)
  catch
    :exit, {:timeout, _call} -> {:error, :wake_recovery_timeout}
    :exit, _reason -> {:error, :wake_capability_unavailable}
  end

  @spec register(atom(), Address.t(), term(), [map()]) :: :ok | {:error, term()}
  def register(instance, %Address{} = address, turn_id, waits) do
    entries =
      for wait <- waits,
          option <- wait.options,
          is_integer(option.deadline),
          do: %{agent_address: address, turn_id: turn_id, wait_id: wait.id, deadline: option.deadline}

    if entries == [] do
      :ok
    else
      GenServer.call(Names.wake(instance), {:register, entries})
    end
  catch
    :exit, _reason -> {:error, :wake_capability_unavailable}
  end

  @spec complete(atom() | nil, Address.t(), term()) :: :ok
  def complete(nil, _address, _turn_id), do: :ok

  def complete(instance, %Address{} = address, turn_id) do
    GenServer.cast(Names.wake(instance), {:complete, address, turn_id})
  end

  @impl true
  def init(opts) do
    state = %{
      instance: Keyword.fetch!(opts, :instance),
      timers: %{},
      queue: :queue.new(),
      queued: %{},
      delivery: nil,
      ready?: false,
      recovery_attempt: 0,
      ready_waiters: []
    }

    {:ok, state, {:continue, :recover}}
  end

  @impl true
  def handle_continue(:recover, state) do
    recover(state)
  end

  @impl true
  def handle_call(:await_ready, _from, %{ready?: true} = state), do: {:reply, :ok, state}

  def handle_call(:await_ready, from, state),
    do: {:noreply, update_in(state.ready_waiters, &[from | &1])}

  def handle_call({:register, entries}, _from, state) do
    case WakeStore.put(state.instance, entries) do
      :ok -> {:reply, :ok, schedule_all(state, entries)}
      {:error, _reason} = error -> {:reply, error, state}
    end
  end

  @impl true
  def handle_cast({:complete, address, turn_id}, state) do
    complete_turn(state, address, turn_id)
  end

  @impl true
  def handle_info({:complete_turn, address, turn_id}, state) do
    complete_turn(state, address, turn_id)
  end

  def handle_info({:timeout, timer, {kind, entry}}, state) when kind in [:wake, :cleanup_wake] do
    key = entry_key(entry)

    if Map.get(state.timers, key) == timer do
      state = %{state | timers: Map.delete(state.timers, key)}

      case kind do
        :wake -> {:noreply, deliver_or_queue(state, entry)}
        :cleanup_wake -> {:noreply, cleanup_wake(state, entry)}
      end
    else
      {:noreply, state}
    end
  end

  def handle_info(:recover, state), do: recover(state)

  def handle_info({ref, result}, %{delivery: {ref, entry}} = state) do
    Process.demonitor(ref, [:flush])
    state = %{state | delivery: nil}

    state =
      case {entry, result} do
        {nil, _result} -> state
        {entry, result} when result in [:ok, :stale] -> cleanup_wake(state, entry)
        {entry, {:error, _reason}} -> start_timer(state, :wake, entry, @retry_ms)
      end

    {:noreply, deliver_next(state)}
  end

  defp start_timer(state, kind, entry, delay) do
    timer = :erlang.start_timer(delay, self(), {kind, entry})
    put_in(state.timers[entry_key(entry)], timer)
  end

  defp deliver_or_queue(state, entry) do
    cond do
      not due?(entry) -> schedule(entry, state)
      state.delivery == nil -> start_delivery(state, entry)
      true -> enqueue(state, entry)
    end
  end

  defp start_delivery(state, entry) do
    # A resumed Flow can register its next wait while this delivery is in flight.
    # The link stops this bounded task if Wake is shut down or crashes.
    task = Task.async(fn -> deliver(state.instance, entry) end)
    %{state | delivery: {task.ref, entry}}
  end

  defp enqueue(state, entry) do
    turn = turn_key(entry)
    key = entry_key(entry)
    token = make_ref()
    queued = Map.update(state.queued, turn, %{key => token}, &Map.put(&1, key, token))
    %{state | queue: :queue.in({entry, token}, state.queue), queued: queued}
  end

  defp deliver_next(state) do
    case :queue.out(state.queue) do
      {:empty, _queue} ->
        state

      {{:value, {entry, token}}, queue} ->
        deliver_queued(state, entry, token, queue)
    end
  end

  defp deliver_queued(state, entry, token, queue) do
    turn = turn_key(entry)
    key = entry_key(entry)
    state = %{state | queue: queue}

    # Completing a Turn invalidates its pending entries without scanning the queue.
    case Map.get(state.queued, turn) do
      %{^key => ^token} = entries ->
        entries = Map.delete(entries, key)

        queued =
          if map_size(entries) == 0,
            do: Map.delete(state.queued, turn),
            else: Map.put(state.queued, turn, entries)

        state = %{state | queued: queued}

        if due?(entry),
          do: start_delivery(state, entry),
          else: entry |> schedule(state) |> deliver_next()

      _removed ->
        deliver_next(state)
    end
  end

  defp complete_turn(state, address, turn_id) do
    case WakeStore.delete_turn(state.instance, address, turn_id) do
      :ok ->
        {:noreply, discard_turn_wakes(state, address, turn_id)}

      {:error, reason} ->
        Logger.warning("Jido wake cleanup failed; retrying",
          instance: state.instance,
          turn_id: turn_id,
          reason: inspect(reason)
        )

        Process.send_after(self(), {:complete_turn, address, turn_id}, @retry_ms)
        {:noreply, state}
    end
  end

  defp discard_turn_wakes(state, address, turn_id) do
    timers =
      Enum.reduce(state.timers, state.timers, fn {key, timer}, timers ->
        case key do
          {^address, ^turn_id, _wait_id, _deadline} ->
            Process.cancel_timer(timer)
            Map.delete(timers, key)

          _ ->
            timers
        end
      end)

    delivery =
      case state.delivery do
        {ref, %{agent_address: ^address, turn_id: ^turn_id}} -> {ref, nil}
        delivery -> delivery
      end

    %{state | timers: timers, delivery: delivery, queued: Map.delete(state.queued, {address, turn_id})}
  end

  defp cleanup_wake(state, entry) do
    case WakeStore.delete(state.instance, entry) do
      :ok ->
        state

      {:error, reason} ->
        log_cleanup_failure(state.instance, entry, reason)
        start_timer(state, :cleanup_wake, entry, @retry_ms)
    end
  end

  defp log_cleanup_failure(instance, entry, reason) do
    Logger.warning("Jido wake cleanup failed; retrying",
      instance: instance,
      turn_id: entry.turn_id,
      wait_id: entry.wait_id,
      reason: inspect(reason)
    )
  end

  defp recover(state) do
    case WakeStore.list(state.instance) do
      {:ok, entries} ->
        state =
          state
          |> schedule_all(entries)

        :ok = Jido.Instance.RuntimeStore.mark_wake_ready(state.instance)
        Enum.each(state.ready_waiters, &GenServer.reply(&1, :ok))

        state =
          state
          |> Map.put(:ready?, true)
          |> Map.put(:recovery_attempt, 0)
          |> Map.put(:ready_waiters, [])

        {:noreply, state}

      {:error, reason} ->
        attempt = state.recovery_attempt + 1
        retry_ms = min(@retry_ms * Integer.pow(2, min(attempt - 1, 5)), @max_recovery_retry_ms)

        Logger.warning("Jido wake recovery failed; retrying",
          instance: state.instance,
          attempt: attempt,
          retry_ms: retry_ms,
          reason: inspect(reason)
        )

        Process.send_after(self(), :recover, retry_ms)
        {:noreply, %{state | recovery_attempt: attempt}}
    end
  end

  defp schedule_all(state, entries), do: Enum.reduce(entries, state, &schedule/2)

  defp schedule(entry, state) do
    key = entry_key(entry)

    if Map.has_key?(state.timers, key) or get_in(state.queued, [turn_key(entry), key]) != nil or
         match?({_ref, ^entry}, state.delivery) do
      state
    else
      delay = max(0, entry.deadline - System.system_time(:millisecond))
      start_timer(state, :wake, entry, min(delay, 4_294_967_295))
    end
  end

  defp deliver(instance, entry) do
    signal =
      Jido.Signal.new!(
        "jido.durable.wake",
        %{turn_id: entry.turn_id, wait_id: entry.wait_id, deadline: entry.deadline},
        id: wake_id(entry),
        source: "/jido/instance/wake"
      )

    case Jido.__deliver_wake__(instance, entry.agent_address, signal) do
      {:ok, %Jido.AgentServer.TurnResult{durability: :durable, status: status}} when status != :uncertain ->
        :ok

      {:error, :result_acknowledgement_required} ->
        case Jido.turn_result(instance, entry.agent_address, entry.turn_id) do
          {:ok, %Jido.AgentServer.TurnResult{}} -> :stale
          {:error, _reason} = error -> error
        end

      {:error, reason} when reason in [:stale_wait, :wait_not_matched, :deleted, :not_found] ->
        :stale

      {:error, _reason} = error ->
        error

      {:ok, _result} ->
        {:error, :wake_outcome_unknown}
    end
  catch
    :exit, _reason -> {:error, :wake_delivery_unavailable}
  end

  defp wake_id(entry) do
    entry
    |> entry_key()
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.url_encode64(padding: false)
  end

  defp entry_key(entry),
    do: {entry.agent_address, entry.turn_id, entry.wait_id, entry.deadline}

  defp turn_key(entry), do: {entry.agent_address, entry.turn_id}

  defp due?(entry), do: entry.deadline <= System.system_time(:millisecond)
end
