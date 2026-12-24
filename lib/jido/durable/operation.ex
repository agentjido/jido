defmodule Jido.Durable.Operation do
  @moduledoc false

  alias Jido.Durable.{Execution, Ref, Runtime, Status}
  alias Jido.Error
  alias Jido.Instance.Names
  alias Jido.Persistence.ContinuationStore
  alias Jido.Persistence.ContinuationStore.Packed

  @max_receive_timeout 4_294_967_295
  @max_deferred_joins 32

  @spec valid_timeout?(term()) :: boolean()
  def valid_timeout?(:infinity), do: true
  def valid_timeout?(ms), do: is_integer(ms) and ms in 0..@max_receive_timeout

  @spec valid_limit?(term()) :: boolean()
  def valid_limit?(:infinity), do: true
  def valid_limit?(limit), do: is_integer(limit) and limit > 0

  @spec with_owner(atom(), Ref.t(), keyword(), (term() -> {:ok, Status.t()} | {:error, term()})) ::
          {:ok, Status.t()} | {:error, term()}
  def with_owner(jido, ref, opts, work) do
    id = Ref.execution_id(ref)
    deadline = deadline(id, Keyword.get(opts, :operation_timeout, :infinity))

    operation = fn ->
      try do
        with :ok <- check_deadline(deadline),
             {:ok, status} <- work.(deadline),
             :ok <- check_deadline(deadline),
             do: {:ok, status}
      after
        ContinuationStore.release_registration(jido, id)
      end
    end

    exclusive(ref, operation)
  end

  @spec exclusive(Ref.t(), (-> result)) :: result | {:error, :execution_busy} when result: term()
  def exclusive(ref, operation) do
    case :global.trans({{__MODULE__, ref}, make_ref()}, operation, [node()], 0) do
      :aborted -> {:error, :execution_busy}
      result -> result
    end
  end

  @spec execute(atom(), Execution.t(), ContinuationStore.profile(), keyword(), term()) ::
          {:ok, Status.t()} | {:error, term()}
  def execute(jido, %Execution{} = execution, config, opts, deadline) do
    with :ok <- check_deadline(deadline), do: execute_owned(jido, execution, config, opts, deadline)
  end

  defp execute_owned(jido, execution, config, opts, deadline) do
    runner = Names.exec_runner(jido)
    id = Ref.execution_id(execution.ref)
    notification = :erlang.alias()
    limit = Keyword.get(opts, :max_components, :infinity)

    open_opts = [
      instance: jido,
      persistence: config,
      new_registration: opts[:new_registration],
      policy: Runtime.execution_policy(execution.exec_opts),
      max_concurrency: Keyword.get(execution.exec_opts, :max_concurrency, 1),
      now: Keyword.get(opts, :now, System.system_time(:millisecond)),
      max_components: limit,
      notify_component:
        if(limit != :infinity, do: fn -> send(notification, {__MODULE__, notification, :component}) end),
      notify: fn -> send(notification, {__MODULE__, notification, :save}) end,
      notify_join: join_notifier(notification, config)
    ]

    try do
      result = open_and_advance(runner, id, execution, open_opts, deadline, notification)

      with :ok <- Runtime.cancel(runner, id),
           :ok <- result,
           {:ok, workflow} <- ContinuationStore.read_workflow(config, id) do
        {:ok, Status.new(execution.ref, workflow)}
      end
    after
      :erlang.unalias(notification)
      flush_progress(notification)
    end
  end

  defp join_notifier(ref, %ContinuationStore.Native{}), do: fn -> send(ref, {__MODULE__, ref, :join}) end

  defp join_notifier(ref, config) do
    if Packed.packed?(config) and config.codec == Jido.Persistence.Codec.Term do
      fn -> send(ref, {__MODULE__, ref, :join}) end
    end
  end

  defp open_and_advance(runner, id, execution, opts, deadline, notification) do
    case Runtime.open(runner, id, execution.instruction, execution.context, opts) do
      {:ok, worker, ^id} ->
        monitor = Process.monitor(worker)

        try do
          advance(runner, id, deadline, notification, monitor, {opts[:max_components], 0})
        after
          Process.demonitor(monitor, [:flush])
        end

      {:halted, _worker, ^id} ->
        :ok

      {:waiting, _waits, _next_wake_at} ->
        :ok

      {:error, _reason} = error ->
        error
    end
  catch
    :exit, reason -> worker_exit(reason)
  end

  defp advance(runner, id, deadline, notification, monitor, {budget, deferred} = progress) do
    check = fn -> check_deadline(deadline) end

    with :ok <- check.() do
      case Runtime.advance(runner, id, check, deferred == 0, budget) do
        :running ->
          receive do
            {__MODULE__, ^notification, event} ->
              advance(runner, id, deadline, notification, monitor, update_progress(progress, event))

            {:DOWN, ^monitor, :process, _pid, reason} ->
              worker_exit(reason)
          after
            remaining(deadline) -> timeout_error(deadline)
          end

        stop when stop in [:complete, :paused] ->
          :ok

        {:waiting, _waits, _next_wake_at} ->
          :ok

        {:error, _reason} = error ->
          error
      end
    end
  end

  defp update_progress({budget, _}, :component), do: {budget - 1, 0}

  defp update_progress({budget, deferred}, :join) when budget != 0 and deferred < @max_deferred_joins,
    do: {budget, deferred + 1}

  defp update_progress({budget, _}, _event), do: {budget, 0}

  defp deadline(id, :infinity), do: {id, :infinity}
  defp deadline(id, ms), do: {id, System.monotonic_time(:millisecond) + ms}
  defp remaining({_id, :infinity}), do: :infinity
  defp remaining({_id, expires_at}), do: max(expires_at - System.monotonic_time(:millisecond), 0)

  defp check_deadline(deadline) do
    if remaining(deadline) == 0, do: timeout_error(deadline), else: :ok
  end

  defp timeout_error({id, _expires_at}) do
    {:error,
     Error.execution_error("durable execution did not reach a stop before timeout", %{
       execution_id: id,
       reason: :timeout,
       retry: true
     })}
  end

  defp worker_exit(reason) do
    {:error, Error.execution_error("durable execution worker exited", %{reason: reason})}
  end

  defp flush_progress(notification) do
    receive do
      {__MODULE__, ^notification, _} -> flush_progress(notification)
    after
      0 -> :ok
    end
  end
end
