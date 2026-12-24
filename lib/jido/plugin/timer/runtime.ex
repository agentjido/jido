defmodule Jido.Plugin.Timer.Runtime do
  @moduledoc false

  use GenServer

  alias Jido.AgentServer, as: Server
  alias Jido.Plugin.{Context, Init}
  alias Jido.Plugin.Timer
  alias Jido.Plugin.Timer.{Cancel, Cron, CronRules, Every, Pause, Resume, Schedule, WallClock}
  alias Jido.Signal
  alias Jido.Signal.Context, as: SignalContext
  alias Jido.Trace

  @spec start_link(Init.t()) :: GenServer.on_start()
  def start_link(%Init{} = init), do: GenServer.start_link(__MODULE__, init)

  @impl true
  def init(%Init{} = init) do
    Process.flag(:trap_exit, true)

    runtime = %{
      agent_server: init.agent_server,
      agent_id: init.agent_id,
      partition: init.partition,
      jido: init.jido,
      options: init.options,
      plugin: init.module,
      state_version: init.state_version,
      cron_jobs: %{},
      dormant_cron: %{},
      desired_cron: %{},
      interval_jobs: %{},
      desired_every: %{},
      last_reconciled_version: nil,
      timers: %{},
      retry_timer: nil,
      retry_token: nil
    }

    {:ok, runtime, {:continue, :reconcile_agent}}
  end

  @impl true
  def handle_continue(:reconcile_agent, runtime) do
    with {:ok, desired} <- current_plugin_state(runtime),
         {desired_cron, desired_every} <- active_definitions(desired),
         {:ok, runtime} <- reconcile_delivery(runtime, desired_cron, desired_every) do
      notify(runtime, {:timer_plugin_ready, self()})
      {:noreply, %{runtime | last_reconciled_version: runtime.state_version}}
    else
      {:error, reason} ->
        {:stop, {:timer_boot_failed, reason}, runtime}

      {:error, reason, runtime} ->
        {:stop, {:timer_boot_failed, reason}, runtime}
    end
  end

  @impl true
  def handle_call(:await_ready, _from, runtime), do: {:reply, :ok, runtime}

  def handle_call(
        {:directive, %Schedule{} = directive, %Context{phase: :directive} = context},
        _from,
        runtime
      ) do
    runtime = %{runtime | state_version: context.state_version}
    signal = scheduled_signal(directive.signal, context)

    case delivery_adapter(runtime) do
      nil ->
        token = make_ref()
        timer = Process.send_after(self(), {:deliver, token, signal}, directive.delay_ms)
        {:reply, :ok, %{runtime | timers: Map.put(runtime.timers, token, timer)}}

      adapter ->
        result = external_schedule(adapter, runtime, context, directive.delay_ms, signal)

        {:reply, result, runtime}
    end
  end

  def handle_call({:directive, directive, %Context{phase: :directive} = context}, _from, runtime)
      when is_struct(directive, Cron) or is_struct(directive, Every) or
             is_struct(directive, Pause) or is_struct(directive, Resume) or
             is_struct(directive, Cancel) do
    if stale_state_version?(runtime.last_reconciled_version, context.state_version) do
      {:reply, :ok, runtime}
    else
      runtime = %{runtime | state_version: context.state_version}
      {desired_cron, desired_every} = active_definitions(context.plugin_state)

      case reconcile_delivery(runtime, desired_cron, desired_every) do
        {:ok, runtime} ->
          runtime =
            runtime
            |> cancel_reconcile_retry()
            |> Map.put(:last_reconciled_version, context.state_version)

          {:reply, :ok, runtime}

        {:error, reason, runtime} ->
          runtime =
            runtime
            |> Map.put(:last_reconciled_version, context.state_version)
            |> schedule_reconcile_retry(context.state_version)

          {:reply, {:error, reason}, runtime}
      end
    end
  end

  @impl true
  def handle_info({:deliver, token, signal}, runtime) do
    case Map.pop(runtime.timers, token) do
      {nil, _timers} ->
        {:noreply, runtime}

      {_timer, timers} ->
        Server.cast(runtime.agent_server, fresh_signal(signal))
        {:noreply, %{runtime | timers: timers}}
    end
  end

  def handle_info({:cron_tick, job_id, token, scheduled_at}, runtime) do
    with {spec, _job, _ref, ^token} <- Map.get(runtime.cron_jobs, job_id) do
      scope = {runtime.jido, runtime.agent_id, runtime.partition}
      generation = Map.get(spec, :generation)
      tick = cron_tick(spec, spec.message, scope, job_id, generation, scheduled_at)
      Server.cast(runtime.agent_server, tick)
    end

    {:noreply, runtime}
  end

  def handle_info({:interval_tick, job_id, token, scheduled_at}, runtime) do
    case Map.get(runtime.interval_jobs, job_id) do
      {spec, _timer, ^token, ^scheduled_at} ->
        scope = {runtime.jido, runtime.agent_id, runtime.partition}
        tick = recurring_tick(spec.message, scope, job_id, spec.generation, scheduled_at)
        Server.cast(runtime.agent_server, tick)
        runtime = %{runtime | interval_jobs: Map.delete(runtime.interval_jobs, job_id)}

        case Map.fetch(runtime.desired_every, job_id) do
          {:ok, ^spec} ->
            restart_interval(runtime, job_id, spec)

          _other ->
            {:noreply, runtime}
        end

      _stale ->
        {:noreply, runtime}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, runtime) do
    case cron_job_by_ref(runtime.cron_jobs, ref) do
      {job_id, {tracked_spec, _job, ^ref, _token}} ->
        runtime = %{runtime | cron_jobs: Map.delete(runtime.cron_jobs, job_id)}
        handle_cron_down(runtime, job_id, tracked_spec, reason)

      nil ->
        {:noreply, runtime}
    end
  end

  def handle_info({:EXIT, _pid, _reason}, runtime), do: {:noreply, runtime}

  def handle_info(
        {:retry_reconcile, token, state_version},
        %{retry_token: token} = runtime
      ) do
    runtime = %{runtime | retry_timer: nil, retry_token: nil}

    case reconcile_delivery(runtime, runtime.desired_cron, runtime.desired_every) do
      {:ok, runtime} ->
        notify(runtime, {:timer_retry_succeeded, state_version})
        {:noreply, %{runtime | last_reconciled_version: state_version}}

      {:error, reason, runtime} ->
        notify(runtime, {:timer_retry_failed, state_version, reason})
        {:noreply, schedule_reconcile_retry(runtime, state_version)}
    end
  end

  def handle_info({:retry_reconcile, _token, _state_version}, runtime),
    do: {:noreply, runtime}

  defp restart_interval(runtime, job_id, spec) do
    case start_interval(runtime, job_id, spec) do
      {:ok, runtime} -> {:noreply, runtime}
      {:error, reason, runtime} -> handle_interval_restart_failure(runtime, job_id, reason)
    end
  end

  @impl true
  def terminate(_reason, runtime) do
    Enum.each(runtime.cron_jobs, fn {_id, {_spec, job, ref, _token}} ->
      Process.demonitor(ref, [:flush])
      SchedEx.cancel(job)
    end)

    Enum.each(runtime.timers, fn {_token, timer} -> :erlang.cancel_timer(timer) end)

    Enum.each(runtime.interval_jobs, fn {_job_id, {_spec, timer, _token, _scheduled_at}} ->
      :erlang.cancel_timer(timer)
    end)

    _ = cancel_reconcile_retry(runtime)
    :ok
  end

  defp current_plugin_state(runtime) do
    case Jido.AgentServer.Worker.plugin_state(runtime.agent_server, runtime.plugin, 5_000) do
      {:ok, state} -> {:ok, state || %{cron: %{}, every: %{}}}
      {:error, reason} -> {:error, reason}
    end
  catch
    :exit, reason -> {:error, {:agent_server_unavailable, reason}}
  end

  defp reconcile_cron(runtime, desired) when is_map(desired) do
    runtime = runtime |> stop_changed_jobs(desired) |> Map.put(:desired_cron, desired)

    Enum.reduce_while(desired, {:ok, runtime}, fn {job_id, spec}, {:ok, runtime} ->
      case ensure_cron_job(runtime, job_id, spec) do
        {:ok, runtime} ->
          {:cont, {:ok, runtime}}

        {:error, reason, runtime} ->
          {:halt, {:error, {:cron_activation_failed, job_id, reason}, runtime}}
      end
    end)
  end

  defp reconcile_delivery(runtime, desired_cron, desired_every)
       when is_map(desired_cron) and is_map(desired_every) do
    runtime = %{runtime | desired_cron: desired_cron, desired_every: desired_every}

    case delivery_adapter(runtime) do
      nil ->
        with {:ok, runtime} <- reconcile_cron(runtime, desired_cron),
             do: reconcile_intervals(runtime, desired_every)

      adapter ->
        schedulable = Map.reject(desired_cron, fn {_job_id, spec} -> CronRules.reboot?(spec.cron_expression) end)

        result =
          if map_size(desired_every) == 0,
            do: adapter_call(adapter, :reconcile, [delivery_context(runtime), schedulable]),
            else: {:error, {:interval_delivery_unsupported, adapter}}

        case result do
          :ok ->
            {:ok, stop_local_delivery(runtime)}

          {:error, reason} ->
            {:error, {:external_reconcile_failed, reason}, runtime}

          other ->
            {:error, {:external_reconcile_invalid_result, other}, runtime}
        end
    end
  end

  defp reconcile_intervals(runtime, desired) when is_map(desired) do
    runtime = runtime |> stop_changed_intervals(desired) |> Map.put(:desired_every, desired)

    Enum.reduce_while(desired, {:ok, runtime}, fn {job_id, spec}, {:ok, runtime} ->
      case ensure_interval_job(runtime, job_id, spec) do
        {:ok, runtime} ->
          {:cont, {:ok, runtime}}

        {:error, reason, runtime} ->
          {:halt, {:error, {:interval_activation_failed, job_id, reason}, runtime}}
      end
    end)
  end

  defp ensure_cron_job(runtime, job_id, spec) do
    case {Map.get(runtime.dormant_cron, job_id), Map.get(runtime.cron_jobs, job_id)} do
      {^spec, _tracked} ->
        {:ok, runtime}

      {_dormant, {^spec, job, _ref, _token}} ->
        ensure_live_cron(runtime, job_id, spec, job)

      {_dormant, nil} ->
        start_tracked_cron(runtime, job_id, spec)
    end
  end

  defp ensure_live_cron(runtime, job_id, spec, job) do
    if Process.alive?(job),
      do: {:ok, runtime},
      else: runtime |> drop_cron_job(job_id) |> start_tracked_cron(job_id, spec)
  end

  defp schedule_reconcile_retry(runtime, state_version) do
    runtime = cancel_reconcile_retry(runtime)
    token = make_ref()
    delay = Keyword.get(runtime.options, :retry_delay_ms, 1_000)
    timer = Process.send_after(self(), {:retry_reconcile, token, state_version}, delay)
    %{runtime | retry_timer: timer, retry_token: token}
  end

  defp cancel_reconcile_retry(%{retry_timer: nil} = runtime), do: runtime

  defp cancel_reconcile_retry(runtime) do
    _ = :erlang.cancel_timer(runtime.retry_timer)
    %{runtime | retry_timer: nil, retry_token: nil}
  end

  defp stop_changed_jobs(runtime, desired) do
    jobs =
      Enum.reduce(runtime.cron_jobs, %{}, fn
        {job_id, {spec, _job, _ref, _token} = tracked}, kept_jobs ->
          if Map.get(desired, job_id) == spec do
            Map.put(kept_jobs, job_id, tracked)
          else
            cancel_tracked_cron(tracked)
            kept_jobs
          end
      end)

    dormant =
      Map.filter(runtime.dormant_cron, fn {job_id, spec} -> Map.get(desired, job_id) == spec end)

    %{runtime | cron_jobs: jobs, dormant_cron: dormant}
  end

  defp stop_changed_intervals(runtime, desired) do
    jobs =
      Enum.reduce(runtime.interval_jobs, %{}, fn
        {job_id, {spec, _timer, _token, _scheduled_at} = tracked}, kept_jobs ->
          if Map.get(desired, job_id) == spec do
            Map.put(kept_jobs, job_id, tracked)
          else
            cancel_interval(tracked)
            kept_jobs
          end
      end)

    %{runtime | interval_jobs: jobs}
  end

  defp ensure_interval_job(runtime, job_id, spec) do
    case Map.get(runtime.interval_jobs, job_id) do
      {^spec, _timer, _token, _scheduled_at} -> {:ok, runtime}
      nil -> start_interval(runtime, job_id, spec)
    end
  end

  defp start_interval(runtime, job_id, spec) do
    scope = {runtime.jido, runtime.agent_id, runtime.partition}

    case validate_scope(spec.generation, scope) do
      :ok ->
        token = make_ref()
        scheduled_at = DateTime.add(DateTime.utc_now(), spec.interval_ms, :millisecond)
        timer = Process.send_after(self(), {:interval_tick, job_id, token, scheduled_at}, spec.interval_ms)
        tracked = {spec, timer, token, scheduled_at}
        {:ok, %{runtime | interval_jobs: Map.put(runtime.interval_jobs, job_id, tracked)}}

      {:error, reason} ->
        {:error, reason, runtime}
    end
  end

  defp cancel_interval({_spec, timer, _token, _scheduled_at}),
    do: :erlang.cancel_timer(timer)

  defp handle_interval_restart_failure(runtime, job_id, reason) do
    notify(runtime, {:timer_retry_scheduled, job_id, :interval_tick, reason})
    {:noreply, schedule_reconcile_retry(runtime, runtime.last_reconciled_version)}
  end

  defp start_tracked_cron(runtime, job_id, spec) do
    token = make_ref()

    case start_cron(runtime, job_id, spec, token) do
      {:ok, job} when is_pid(job) ->
        tracked = {spec, job, Process.monitor(job), token}

        {:ok,
         %{
           runtime
           | cron_jobs: Map.put(runtime.cron_jobs, job_id, tracked),
             dormant_cron: Map.delete(runtime.dormant_cron, job_id)
         }}

      :ignore ->
        notify(runtime, {:timer_cron_dormant, job_id})
        {:ok, %{runtime | dormant_cron: Map.put(runtime.dormant_cron, job_id, spec)}}

      {:error, reason} ->
        {:error, reason, runtime}
    end
  end

  defp drop_cron_job(runtime, job_id) do
    case Map.pop(runtime.cron_jobs, job_id) do
      {{_spec, _job, ref, _token}, jobs} ->
        Process.demonitor(ref, [:flush])
        %{runtime | cron_jobs: jobs}

      {nil, _jobs} ->
        runtime
    end
  end

  defp cron_job_by_ref(cron_jobs, ref) do
    Enum.find(cron_jobs, fn {_job_id, {_spec, _job, job_ref, _token}} -> job_ref == ref end)
  end

  defp cancel_tracked_cron({_spec, job, ref, _token}) do
    Process.demonitor(ref, [:flush])
    SchedEx.cancel(job)
  end

  defp start_cron(runtime, job_id, spec, token) do
    scope = {runtime.jido, runtime.agent_id, runtime.partition}
    generation = Map.get(spec, :generation)
    options = Keyword.put(Keyword.take(runtime.options, [:time_scale]), :timezone, spec.timezone)
    runtime_pid = self()
    time_scale = Keyword.get(options, :time_scale, SchedEx.IdentityTimeScale)

    with false <- CronRules.reboot?(spec.cron_expression),
         :ok <- validate_scope(generation, scope),
         :ok <- validate_time_scale_runtime(time_scale, spec.timezone) do
      SchedEx.run_every(
        fn scheduled_at ->
          scheduled_at
          |> await_cron_slot(options)
          |> deliver_cron_tick(runtime_pid, job_id, token, scheduled_at)
        end,
        spec.cron_expression,
        options
      )
    else
      true -> :ignore
      {:error, _reason} = error -> error
    end
  end

  defp await_cron_slot(time, options) do
    if Keyword.get(options, :time_scale, SchedEx.IdentityTimeScale) == SchedEx.IdentityTimeScale do
      WallClock.wait_until(time)
    else
      :ok
    end
  end

  defp deliver_cron_tick(:ok, runtime, job_id, token, scheduled_at),
    do: send(runtime, {:cron_tick, job_id, token, scheduled_at})

  defp deliver_cron_tick(:cancelled, _runtime, _job_id, _token, _scheduled_at),
    do: exit(:normal)

  defp handle_cron_down(runtime, job_id, tracked_spec, reason) do
    case {reason, Map.fetch(runtime.desired_cron, job_id)} do
      {:normal, {:ok, ^tracked_spec}} ->
        notify(runtime, {:timer_cron_dormant, job_id})

        {:noreply, %{runtime | dormant_cron: Map.put(runtime.dormant_cron, job_id, tracked_spec)}}

      {_reason, {:ok, spec}} ->
        restart_cron(runtime, job_id, spec, reason)

      {_reason, :error} ->
        {:noreply, runtime}
    end
  end

  defp restart_cron(runtime, job_id, spec, reason) do
    case start_tracked_cron(runtime, job_id, spec) do
      {:ok, runtime} ->
        {:noreply, runtime}

      {:error, restart_reason, runtime} ->
        notify(runtime, {:timer_retry_scheduled, job_id, reason, restart_reason})
        {:noreply, schedule_reconcile_retry(runtime, runtime.last_reconciled_version)}
    end
  end

  defp cron_tick(_spec, signal, scope, job, generation, time),
    do: recurring_tick(signal, scope, job, generation, time)

  defp recurring_tick(signal, _scope, _job, nil, _time), do: fresh_signal(signal)

  defp recurring_tick(signal, scope, job, generation, time) do
    {:ok, tick} = Timer.occurrence_signal(signal, scope, job, generation, time)
    tick
  end

  defp validate_scope(nil, _scope), do: :ok
  defp validate_scope(_generation, scope), do: CronRules.validate_occurrence_scope(scope)

  defp validate_time_scale_runtime(time_scale, timezone) do
    with {:ok, speedup} <- time_scale_call(:speedup, &time_scale.speedup/0),
         :ok <- validate_time_scale_speedup(speedup),
         {:ok, now} <- time_scale_call(:now, fn -> time_scale.now(timezone) end) do
      validate_time_scale_now(now)
    end
  end

  defp validate_time_scale_speedup(speedup) when is_number(speedup) and speedup > 0, do: :ok
  defp validate_time_scale_speedup(speedup), do: {:error, {:invalid_time_scale_speedup, speedup}}

  defp validate_time_scale_now(%DateTime{}), do: :ok
  defp validate_time_scale_now(now), do: {:error, {:invalid_time_scale_now, now}}

  defp time_scale_call(callback, fun) do
    {:ok, fun.()}
  rescue
    error -> {:error, {:time_scale_unavailable, callback, {:error, error}}}
  catch
    kind, reason -> {:error, {:time_scale_unavailable, callback, {kind, reason}}}
  end

  defp scheduled_signal(%Signal{} = signal, %Context{effective_signal: source}),
    do: propagate(signal, source)

  defp propagate(%Signal{} = signal, %Signal{} = source) do
    case SignalContext.get_trace(source) do
      %Trace{} = trace ->
        case SignalContext.put_trace(signal, Trace.child(trace, causation_id: source.id)) do
          {:ok, traced} -> traced
          {:error, _reason} -> signal
        end

      _trace ->
        signal
    end
  end

  defp fresh_signal(%Signal{} = signal) do
    signal
    |> Jido.Signal.Codec.to_map()
    |> Map.delete("id")
    |> Signal.new!()
  end

  defp delivery_adapter(runtime), do: Keyword.get(runtime.options, :delivery_adapter)

  defp external_schedule(adapter, runtime, context, delay_ms, signal) do
    case adapter_call(adapter, :schedule, [delivery_context(runtime, context), delay_ms, signal]) do
      :ok -> :ok
      {:error, reason} -> {:error, {:external_schedule_failed, reason}}
      other -> {:error, {:external_schedule_invalid_result, other}}
    end
  end

  defp stop_local_delivery(runtime) do
    Enum.each(runtime.cron_jobs, fn {_id, tracked} -> cancel_tracked_cron(tracked) end)
    Enum.each(runtime.timers, fn {_token, timer} -> :erlang.cancel_timer(timer) end)

    Enum.each(runtime.interval_jobs, fn {_id, tracked} -> cancel_interval(tracked) end)

    %{
      runtime
      | cron_jobs: %{},
        dormant_cron: %{},
        interval_jobs: %{},
        timers: %{}
    }
  end

  defp active_definitions(state) when is_map(state) do
    cron = Map.get(state, :cron, %{})

    every =
      state
      |> Map.get(:every, %{})
      |> Map.filter(fn {_job_id, spec} -> spec.status == :running end)

    {cron, every}
  end

  defp delivery_context(runtime, context \\ nil) do
    %{
      agent_id: runtime.agent_id,
      jido: runtime.jido,
      partition: runtime.partition,
      scope: {runtime.jido, runtime.agent_id, runtime.partition},
      state_version: context_state_version(context, runtime.state_version),
      turn_id: context_turn_id(context)
    }
  end

  defp context_state_version(%Context{state_version: version}, _default), do: version
  defp context_state_version(_context, default), do: default
  defp context_turn_id(%Context{turn_id: turn_id}), do: turn_id
  defp context_turn_id(_context), do: nil

  defp adapter_call(adapter, function, arguments) do
    apply(adapter, function, arguments)
  rescue
    exception -> {:error, {:adapter_exception, Exception.message(exception)}}
  catch
    kind, reason -> {:error, {:adapter_failure, kind, reason}}
  end

  defp notify(runtime, message) do
    if pid = Keyword.get(runtime.options, :test), do: send(pid, message)
    :ok
  end

  defp stale_state_version?(nil, _incoming), do: false

  defp stale_state_version?(last, incoming)
       when is_integer(last) and is_integer(incoming),
       do: incoming <= last
end
