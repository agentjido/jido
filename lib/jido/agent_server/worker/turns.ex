defmodule Jido.AgentServer.Worker.Turns do
  @moduledoc false

  require Logger

  alias Jido.Agent
  alias Jido.Agent.Validation
  alias Jido.AgentServer.{Effects, Lifecycle, Plugin, ReplyGate}
  alias Jido.AgentServer.Plugin.Callbacks, as: PluginCallbacks
  alias Jido.AgentServer.Supervisor, as: ServerSupervisor
  alias Jido.AgentServer.Worker.{Activation, Execution, Options, Projection}
  alias Jido.Durable.Continuation
  alias Jido.Exec.Wait
  alias Jido.Signal
  alias Jido.Telemetry.AgentServer, as: AgentServerTelemetry
  alias Jido.Trace.Context, as: TraceContext
  alias Runic.Runner

  @active_turn_phases [
    :preparing,
    :starting,
    :running,
    :waiting,
    :hibernating,
    :settling,
    :cleaning,
    :reconfiguring,
    :saving,
    :effects
  ]

  defp postpone_turn(type, token, data, reply_gate) do
    case Lifecycle.queue_decision(data.postponed, token, data.max_postponed_signals) do
      :duplicate ->
        {:keep_state_and_data, [:postpone]}

      {:overloaded, count} ->
        reject_turn(
          type,
          {:overloaded, %{limit: data.max_postponed_signals, postponed: count}},
          data,
          reply_gate
        )

      :accept ->
        next = put_in(data.postponed[token], {type, reply_gate})
        {:keep_state, next, [:postpone]}
    end
  end

  @spec reject_turn(:gen_statem.event_type(), term(), map(), pid() | nil) ::
          {:keep_state, map(), [:gen_statem.reply_action()]}
  def reject_turn(type, reason, data, reply_gate) do
    ReplyGate.done(reply_gate)
    {:keep_state, data, turn_rejection(type, reason, data)}
  end

  @spec turn_rejection(:cast | {:call, :gen_statem.from()}, term(), map()) :: [:gen_statem.reply_action()]
  def turn_rejection(:cast, reason, data) do
    Logger.warning("AgentServer cast dropped", agent_id: data.agent.id, reason: reason)
    []
  end

  def turn_rejection({:call, from}, reason, _data), do: Projection.reply(from, {:error, reason})

  @spec reject_postponed_turn(:gen_statem.event_type(), term(), term(), map(), pid() | nil) ::
          {:keep_state, map(), [:gen_statem.reply_action()]}
  def reject_postponed_turn(type, token, reason, data, reply_gate) do
    {request, postponed} = Map.pop(data.postponed, token)
    data = %{data | postponed: postponed}

    case request do
      :rejected -> {:keep_state, data, []}
      _ -> reject_turn(type, reason, data, reply_gate)
    end
  end

  @spec handle_turn(:gen_statem.event_type(), tuple(), atom(), map()) ::
          :gen_statem.event_handler_result(atom())
  def handle_turn(
        type,
        {:turn, token, _signal, _context, _deadline, reply_gate, _result_handoff},
        :handoff_pending,
        data
      ) do
    postpone_turn(type, token, data, reply_gate)
  end

  def handle_turn(
        type,
        {:turn, {target, _request} = token, signal, context, deadline, reply_gate, result_handoff},
        :idle,
        data
      ) do
    data = %{data | postponed: Map.delete(data.postponed, token)}

    with :ok <- Options.cluster_admission_status(data),
         :ok <- Lifecycle.admission_status(deadline),
         :ok <- result_handoff_status(result_handoff, data),
         :error <- Continuation.terminal_result(data.server_turn) do
      case retry_input(target, data.server_turn, signal) do
        :new when is_tuple(target) or signal.type == "jido.durable.wake" ->
          reject_turn(type, :stale_wait, data, reply_gate)

        :new ->
          start_turn(
            type,
            signal,
            context,
            data,
            {:turn, target, result_handoff},
            reply_gate
          )

        {:ok, result} ->
          reply_retry_result(type, data, reply_gate, result)

        {:completed, completed_turn_id} ->
          reply_retry_result(
            type,
            data,
            reply_gate,
            Projection.completed_retry_result(data, completed_turn_id)
          )

        {:error, reason} ->
          reject_turn(type, reason, data, reply_gate)
      end
    else
      {:ok, _result} -> reject_turn(type, :result_acknowledgement_required, data, reply_gate)
      {:error, reason} -> reject_turn(type, reason, data, reply_gate)
    end
  end

  def handle_turn(
        type,
        {:turn, {target, _request} = token, signal, _context, deadline, reply_gate, _result_handoff},
        :waiting,
        %{active: %{operation: nil}} = data
      ) do
    data = %{data | postponed: Map.delete(data.postponed, token)}

    with :ok <- Options.cluster_admission_status(data),
         :ok <- Lifecycle.admission_status(deadline),
         {:ok, wait} <- select_wait(target, data.active, signal),
         {:ok, input} <- Wait.input(wait.id, signal) do
      begin_durable_resume(data, signal, type, reply_gate, input, :event)
    else
      :wake -> resume_durable_timer(data, signal, type, reply_gate)
      {:error, reason} -> reject_turn(type, reason, data, reply_gate)
    end
  end

  def handle_turn(
        type,
        {:turn, token, _signal, _context, deadline, reply_gate, _result_handoff},
        phase,
        data
      )
      when phase in @active_turn_phases do
    admission =
      if Lifecycle.reentrant?(type, data),
        do: {:error, :reentrant_turn},
        else: Lifecycle.admission_status(deadline)

    case admission do
      {:error, reason} ->
        reject_postponed_turn(type, token, reason, data, reply_gate)

      :ok ->
        postpone_turn(type, token, data, reply_gate)
    end
  end

  def handle_turn(_type, _event, phase, _data), do: {:stop, {:unexpected_event, phase}}

  # A queued decision can reach idle after another caller has won. Only
  # the exact target can read a saved result. Never start a new Turn.
  defp retry_input({turn_id, wait_id}, %{id: turn_id, resume: %{input: %{wait_id: wait_id}}} = receipt, signal),
    do: Continuation.retry(receipt, signal)

  defp retry_input({_turn_id, _wait_id}, _receipt, _signal), do: {:error, :stale_wait}
  defp retry_input(_turn_id, receipt, signal), do: Continuation.retry(receipt, signal)

  defp select_wait({turn_id, wait_id}, %{turn_id: turn_id, waits: waits}, signal) do
    with %Wait{} = wait <- Enum.find(waits, &(&1.id == wait_id)),
         true <- Wait.matches?(wait, signal.type, signal.data) do
      {:ok, wait}
    else
      nil -> {:error, :stale_wait}
      false -> {:error, :wait_not_matched}
    end
  end

  defp select_wait({_turn_id, _wait_id}, _active, _signal), do: {:error, :stale_turn}

  defp select_wait(_turn_id, active, signal) do
    cond do
      Execution.durable_wake?(signal) -> :wake
      wait = Enum.find(active.waits, &Wait.matches?(&1, signal.type, signal.data)) -> {:ok, wait}
      true -> {:error, :wait_not_matched}
    end
  end

  @spec accept_topology_handoff(
          :gen_statem.from(),
          term(),
          term(),
          term(),
          term(),
          Agent.Address.t() | true,
          atom(),
          map()
        ) :: :gen_statem.event_handler_result(atom())
  def accept_topology_handoff(
        from,
        id,
        %Agent.Address{} = address,
        %Signal{} = signal,
        {origin, expires} = deadline,
        sender,
        phase,
        data
      )
      when is_binary(id) and byte_size(id) > 0 do
    if valid_handoff?(origin, expires, sender) do
      cond do
        address != data.agent_address ->
          {:keep_state_and_data, Projection.reply(from, {:error, :topology_address_mismatch})}

        Map.has_key?(data.topology_handoffs.accepted, id) ->
          {:keep_state_and_data, Projection.reply(from, :accepted)}

        data.persistence in [nil, false] ->
          {:keep_state_and_data, Projection.reply(from, {:error, :persistence_required})}

        topology_busy?(data, phase) ->
          {:keep_state_and_data, Projection.reply(from, {:error, :topology_receiver_busy})}

        true ->
          start_topology_turn(from, id, signal, deadline, sender, data)
      end
    else
      {:keep_state_and_data, Projection.reply(from, {:error, :invalid_topology_handoff})}
    end
  end

  def accept_topology_handoff(from, _id, _address, _signal, _deadline, _sender, _phase, _data),
    do: {:keep_state_and_data, Projection.reply(from, {:error, :invalid_topology_handoff})}

  defp valid_handoff?(origin, expires, sender) do
    is_atom(origin) and is_integer(expires) and (sender == true or is_struct(sender, Agent.Address))
  end

  @spec handle_operation_reply(atom(), term(), map()) :: :gen_statem.event_handler_result(atom())
  def handle_operation_reply(phase, result, %{active: %{operation: operation}} = data) do
    completion = Execution.complete_operation(operation)
    data = put_in(data.active.operation, nil)

    cond do
      completion == :expired ->
        stop_durable(data, :indeterminate)

      phase not in [:cleaning, :saving, :effects] and Execution.expired?(data.active) ->
        abort_turn(phase, data, :turn_timeout)

      operation.storage_timeout ->
        durable_operation_result(operation.kind, result, data)

      true ->
        operation_result(operation.kind, result, data)
    end
  end

  defp topology_busy?(data, phase) do
    phase != :idle or data.admission_mode != :open or
      match?({:ok, _}, Continuation.terminal_result(data.server_turn))
  end

  defp start_topology_turn(from, id, signal, deadline, sender, data) do
    with :ok <- Options.cluster_admission_status(data),
         :ok <- Lifecycle.admission_status(deadline),
         {:ok, signal} <- Validation.normalize_signal(signal),
         {:ok, accepted} <- Execution.topology_acceptance(data.topology_handoffs.accepted, id, sender) do
      start_turn(:cast, signal, %{}, data, {:topology, id, {from, accepted}})
    else
      {:error, reason} -> {:keep_state_and_data, Projection.reply(from, {:error, reason})}
    end
  end

  @spec turn_timeout(String.t(), atom(), map()) :: :gen_statem.event_handler_result(atom())
  def turn_timeout(id, phase, data) do
    cond do
      data.active.deadline == :infinity ->
        :keep_state_and_data

      Execution.expired?(data.active) ->
        abort_turn(phase, data, :turn_timeout)

      true ->
        Execution.cancel_timer(data.active)
        remaining = Execution.remaining_wait(data.active.deadline)
        timer = Process.send_after(self(), {:turn_timeout, id}, min(remaining, Lifecycle.max_timeout()))
        {:keep_state, put_in(data.active.timer, timer)}
    end
  end

  @spec start_turn(:cast | {:call, :gen_statem.from()}, Signal.t(), map(), map(), tuple(), pid() | nil) ::
          {:next_state, atom(), map()}
  def start_turn(type, signal, context, data, mode, reply_gate \\ nil) do
    data = Activation.cancel_idle(data)

    from =
      case type do
        {:call, from} -> from
        :cast -> nil
      end

    {turn_id, timeout} = turn_limits(mode, data.turn_timeout)
    {chain_id, chain_order, predecessor_id} = turn_chain(mode, turn_id)
    {resume_input, resume_kind} = pending_input(mode)

    agent = data.agent
    trace = TraceContext.begin_turn(signal)

    span =
      AgentServerTelemetry.start_turn(
        Map.merge(Jido.Trace.metadata(trace), %{
          agent_id: agent.id,
          agent_module: agent.module,
          agent_name: agent.name,
          signal_type: signal.type,
          turn_id: turn_id,
          signal_id: signal.id
        })
      )

    TraceContext.put(span.trace)
    context = context |> Map.put(:turn_id, turn_id) |> Map.put(:trace_context, span.trace)
    {deadline, timer} = Execution.arm_turn_timer(turn_id, timeout)

    active = %{
      from: from,
      requester: reply_gate,
      span: span,
      signal_type: signal.type,
      outcome: nil,
      effects: [],
      effect_index: 0,
      effect_timer: nil,
      effect_deadline: nil,
      effect_outcome: nil,
      reply: nil,
      failure_stage: nil,
      turn_id: turn_id,
      chain_id: chain_id,
      chain_order: chain_order,
      handoff_predecessor_id: predecessor_id,
      signal_id: signal.id,
      source_signal: signal,
      turn_context: Map.drop(context, [:turn_id, :trace_context]),
      commit_hooks: [],
      topology_acceptance: topology_acceptance(mode),
      topology_sends: [],
      start_version: data.state_version,
      prepared: nil,
      operation: nil,
      worker: nil,
      worker_ref: nil,
      execution_id: nil,
      # Temporary Workers belong to this AgentServer process. Durable startup
      # replaces this key with the stable execution identity for recovery.
      worker_id: {:jido_turn, self(), turn_id},
      durable: match?({:restore, _}, mode),
      result_handoff: result_handoff(mode),
      persisted:
        match?({:restore, _}, mode) or
          (match?({:handoff, _}, mode) and data.persistence not in [nil, false]),
      durable_finalized: false,
      durable_next: nil,
      advance_pending: false,
      resume_input: resume_input,
      resume_kind: resume_kind,
      waits: [],
      wait_deadline: nil,
      wait_error: nil,
      result: nil,
      abort_reason: nil,
      cancel_waiters: [],
      deadline: deadline,
      timer: timer
    }

    begin_turn_execution(mode, data, active, signal, context, agent)
  end

  defp turn_limits({kind, receipt}, _timeout) when kind in [:restore, :handoff] do
    timeout =
      case receipt.expires_at do
        :infinity -> :infinity
        expires -> max(0, expires - System.system_time(:millisecond))
      end

    {receipt.id, timeout}
  end

  defp turn_limits({:turn, id, _handoff}, timeout), do: {id, timeout}
  defp turn_limits({:topology, id, _acceptance}, timeout), do: {id, timeout}

  defp turn_chain({:handoff, receipt}, _id), do: {receipt.chain_id, receipt.chain_order, receipt.predecessor_id}
  defp turn_chain(_mode, id), do: {id, 0, nil}

  defp topology_acceptance({:topology, _id, acceptance}), do: acceptance
  defp topology_acceptance(_mode), do: nil

  defp result_handoff({kind, receipt}) when kind in [:restore, :handoff], do: Map.get(receipt, :result_handoff, false)
  defp result_handoff({:turn, _id, value}), do: value
  defp result_handoff({:topology, _id, _from}), do: false

  defp pending_input({mode, %{resume: %{input: input, result: nil}}}) when mode in [:restore, :handoff] do
    kind = if match?(%{event: "jido.durable.wake"}, input), do: :timer, else: :event
    {input, kind}
  end

  defp pending_input(_mode), do: {nil, nil}

  defp begin_turn_execution({:restore, receipt}, data, active, _signal, context, agent) do
    Execution.operation(:restore_turn, %{data | active: active}, fn ->
      with {:ok, live} <- Plugin.revalidate(agent, receipt, context, data),
           do: Lifecycle.restore_continuation(agent, live, context, data.plugin_specs)
    end)
  end

  defp begin_turn_execution({:handoff, receipt}, data, active, _signal, context, agent) do
    Execution.operation(:restore_handoff, %{data | active: active, pending_handoff: nil}, fn ->
      with {:ok, live} <- Plugin.revalidate(agent, receipt, context, data),
           do: Lifecycle.restore_handoff(agent, live, context, data.plugin_specs)
    end)
  end

  defp begin_turn_execution(mode, data, active, signal, context, agent) when elem(mode, 0) in [:turn, :topology] do
    Execution.operation(:prepare, %{data | active: active}, fn ->
      Execution.prepare_turn(agent, signal, context, data)
    end)
  end

  @spec abort_turn(atom(), map(), term()) :: :gen_statem.event_handler_result(atom())
  def abort_turn(phase, %{active: %{persisted: true, durable_finalized: false}} = data, reason) do
    Execution.shutdown_operation(data.active.operation)

    if phase == :effects and data.active.effect_timer,
      do: Process.cancel_timer(data.active.effect_timer)

    data = put_in(data.active.operation, nil)
    status = if reason == :cancelled, do: :cancelled, else: :failed
    result = {:error, reason}

    projected =
      Projection.projected_turn_result(data, result, data.agent_revision, data.state_version + 1)

    receipt =
      data.server_turn
      |> Continuation.put_status!(status)
      |> put_resume_result(data, projected)
      |> maybe_retain_result(data, projected)

    data =
      data
      |> Map.put(:server_turn, receipt)
      |> put_in([:active, :durable_next], {:abort, phase, reason})

    Execution.durable_write(:durable_terminal, data, data.agent, receipt)
  end

  def abort_turn(:cleaning, data, reason) do
    data =
      if data.active.abort_reason, do: data, else: put_in(data.active.failure_stage, :cleaning)

    {:keep_state, put_in(data.active.abort_reason, data.active.abort_reason || reason)}
  end

  def abort_turn(phase, data, reason) do
    # Stop the lifecycle task before checking for a Worker. A startup request
    # may already be in the local Worker supervisor mailbox.
    Execution.shutdown_operation(data.active.operation)

    if phase == :effects and data.active.effect_timer,
      do: Process.cancel_timer(data.active.effect_timer)

    data = put_in(data.active.operation, nil)
    data = put_in(data.active.failure_stage, phase)
    Execution.cleanup(put_in(data.active.abort_reason, reason), nil)
  end

  @spec stop_durable(map(), term()) :: :gen_statem.event_handler_result(atom())
  def stop_durable(data, reason) do
    if Activation.reconciliation_failure?(reason) do
      fault_durable(data, reason)
    else
      stop_failed(data, Projection.execution_error("Required durable commit failed", reason), :saving)
    end
  end

  @spec stop_failed(map(), term(), atom()) :: :gen_statem.event_handler_result(atom())
  def stop_failed(data, _error, :effects) do
    Execution.shutdown_operation(data.active.operation)
    data = record_effects(data, :indeterminate)
    {:stop, {:shutdown, :effect_lifecycle_failed}, %{data | active: nil}}
  end

  def stop_failed(data, error, phase) do
    data =
      if data.active && is_nil(data.active.outcome),
        do: record_outcome(data, :indeterminate, phase, false, 0),
        else: data

    replies =
      if data.active do
        failure =
          if data.cluster_owner,
            do: Jido.Instance.Cluster.transport_failure(:call, :worker_unavailable),
            else: {:error, error}

        Projection.reply(data.active.from, failure) ++
          Projection.cancel_replies(data.active, {:error, error})
      else
        []
      end

    {:stop_and_reply, {:shutdown, :execution_lifecycle_failed}, replies, data}
  end

  @spec before_commit_timed_out(map()) :: :gen_statem.event_handler_result(atom())
  def before_commit_timed_out(%{persistence: persistence} = data) when persistence in [nil, false],
    do: stop_durable(data, :indeterminate)

  def before_commit_timed_out(data) do
    Execution.shutdown_operation(data.active.operation)
    reject_commit(put_in(data.active.operation, nil), :before_commit_timeout)
  end

  @spec effect_timed_out(map()) :: :gen_statem.event_handler_result(atom())
  def effect_timed_out(data) do
    Execution.shutdown_operation(data.active.operation)
    finish_effects(put_in(data.active.operation, nil), :timed_out)
  end

  @spec next_effect(map()) :: :gen_statem.event_handler_result(atom())
  def next_effect(data) do
    active = data.active

    next =
      case active.commit_hooks do
        [plugin | _] -> {:commit_hook, plugin}
        [] -> Effects.next(active, System.monotonic_time(:millisecond))
      end

    case next do
      :timed_out ->
        finish_effects(data, :timed_out)

      {:commit_hook, plugin} ->
        Execution.operation(:commit_hook, data, fn -> Plugin.after_commit(data, active, plugin) end)

      :done ->
        finish_effects(data, :succeeded)

      {:effect, directive} ->
        context = Projection.effect_context(data)

        Execution.operation(:effect, data, fn ->
          dispatch_effect(data, active, directive, context)
        end)
    end
  end

  defp dispatch_effect(data, active, directive, context) do
    case Plugin.dispatch(data, active, directive) do
      :unowned -> Effects.run(directive, nil, context)
      result -> result
    end
  end

  @spec cancel_pending_handoff(map(), map(), :gen_statem.from()) :: :gen_statem.event_handler_result(atom())
  def cancel_pending_handoff(data, pending, cancel_from) do
    active = %{pending.active | cancel_waiters: [cancel_from | pending.active.cancel_waiters]}

    data = %{
      data
      | active: active,
        pending_handoff: nil,
        server_turn: if(active.persisted, do: pending.receipt, else: data.server_turn)
    }

    abort_turn(:effects, data, :cancelled)
  end

  defp result_handoff_status(true, %{persistence: persistence}) when persistence in [nil, false],
    do: {:error, :persistence_required}

  defp result_handoff_status(_result_handoff, _data), do: :ok

  defp reply_retry_result(type, data, reply_gate, result) do
    ReplyGate.done(reply_gate)

    case type do
      :cast -> {:keep_state, Activation.arm_idle(data)}
      {:call, from} -> {:keep_state, Activation.arm_idle(data), Projection.reply(from, {:ok, result})}
    end
  end

  defp begin_durable_resume(data, signal, type, reply_gate, input, kind) do
    from = if match?({:call, _}, type), do: elem(type, 1), else: nil

    # This is still the original Turn. Its timer includes time spent waiting.
    active = %{
      data.active
      | from: from,
        requester: reply_gate,
        signal_id: signal.id,
        resume_input: input,
        resume_kind: kind
    }

    receipt = Continuation.put_resume_input!(data.server_turn, input)
    data = %{data | active: active, server_turn: receipt}
    Execution.durable_write(:durable_resume_intent, data, data.agent, receipt)
  end

  defp resume_durable_timer(data, signal, type, reply_gate) do
    wake = signal.data

    valid? =
      wake.turn_id == data.active.turn_id and
        Enum.any?(data.active.waits, fn wait ->
          wait.id == wake.wait_id and
            Enum.any?(wait.options, &(&1.deadline == wake.deadline))
        end) and wake.deadline <= System.system_time(:millisecond)

    if valid? do
      {:ok, input} = Wait.input(wake.wait_id, signal)
      begin_durable_resume(data, signal, type, reply_gate, input, :timer)
    else
      reject_turn(type, :stale_wait, data, reply_gate)
    end
  end

  defp operation_result(kind, {:ok, prepared}, data)
       when kind in [:prepare, :restore_turn, :restore_handoff] do
    data = put_in(data.active.prepared, prepared)

    case Lifecycle.durable_instruction(prepared) do
      {:ok, %{kind: :flow}} when data.persistence not in [nil, false] ->
        if kind in [:restore_turn, :restore_handoff] do
          Execution.start_durable_worker(put_in(data.active.durable, true))
        else
          prepare_durable_turn(data, prepared)
        end

      _instruction when not is_nil(data.active.topology_acceptance) ->
        Execution.cleanup(data, {:error, :durable_topology_flow_required})

      _instruction ->
        owner = self()
        runner = data.runner
        id = data.active.worker_id
        exec_opts = data.exec_opts

        Execution.operation(:start, data, fn ->
          Execution.start_runic_worker(runner, id, owner, prepared, exec_opts, kind)
        end)
    end
  end

  defp operation_result(kind, {:error, :stale_plugin_input} = error, data)
       when kind in [:restore_turn, :restore_handoff],
       do: finish(put_in(data.active.failure_stage, :preparing), error)

  defp operation_result(kind, {:error, reason}, data)
       when kind in [:restore_turn, :restore_handoff],
       do: stop_durable(data, reason)

  defp operation_result(:prepare_handoff, {:ok, receipt}, data) do
    finish(put_in(data, [:active, :handoff_receipt], receipt), data.active.result)
  end

  defp operation_result(:prepare_handoff, {:error, reason}, data),
    do: Execution.cleanup(put_in(data.active.failure_stage, :preparing), {:error, reason})

  defp operation_result(:release_handoff, {:ok, receipt}, data) do
    data = put_in(data.active.handoff_receipt, receipt)

    if data.persistence in [nil, false] do
      handoff_transition(data)
    else
      data = %{data | server_turn: receipt}
      Execution.durable_write(:durable_release, data, data.agent, receipt)
    end
  end

  defp operation_result(:release_handoff, {:error, reason}, data),
    do: abort_turn(:effects, put_in(data.active.failure_stage, :preparing), reason)

  defp operation_result(:start, {:ok, worker, input, context}, data) do
    # Publish ownership before execution can call back into this server.
    active = %{data.active | worker: worker, worker_ref: Process.monitor(worker)}
    runner = data.runner
    id = active.worker_id
    policy = Lifecycle.execution_policy(data.exec_opts)

    case ServerSupervisor.remember_execution(data.activation_state, runner, id, worker) do
      :ok ->
        Execution.operation(:execute, %{data | active: active}, fn ->
          Runner.start_execution(runner, id, Jido.Exec.Fact.local_value(input),
            run_context: %{_global: context},
            scheduler_policies: [{:default, policy}]
          )
        end)

      error ->
        operation_result(:start, error, %{data | active: active})
    end
  end

  defp operation_result(:execute, {:ok, execution_id}, data),
    do: {:next_state, :running, put_in(data.active.execution_id, execution_id)}

  defp operation_result(:cleanup, :ok, data) do
    ServerSupervisor.forget_execution(data.activation_state)
    if data.active.worker_ref, do: Process.demonitor(data.active.worker_ref, [:flush])

    data = data |> put_in([:active, :worker], nil) |> put_in([:active, :worker_ref], nil)

    cond do
      data.active.abort_reason -> finish(data, {:error, data.active.abort_reason})
      Execution.expired?(data.active) -> finish(data, {:error, :turn_timeout})
      true -> finish(data, data.active.result)
    end
  end

  defp operation_result(:cleanup, {:error, reason}, data) do
    stop_failed(
      data,
      Projection.execution_error("Worker cleanup could not be confirmed", reason),
      :cleaning
    )
  end

  defp operation_result(:save, result, data) do
    {timer, deadline} = data.active.storage
    Process.cancel_timer(timer)

    case Lifecycle.write_result(result, deadline) do
      {:committed, receipt} ->
        publish_commit(%{data | server_turn: receipt}, data.active.result)

      {:rejected, reason} ->
        reject_commit(data, reason)

      :ok ->
        publish_failed_result(data, data.active.result)

      {:error, reason} ->
        stop_durable(data, reason)
    end
  end

  defp operation_result(:before_commit, result, data) do
    {timer, deadline} = data.active.storage
    Process.cancel_timer(timer)

    if System.monotonic_time(:millisecond) >= deadline do
      before_commit_timed_out(data)
    else
      case result do
        :ok -> commit_candidate(data, data.active.result)
        {:with_checkpoint, change} -> commit_candidate(data, data.active.result, change)
        {:error, :indeterminate} -> stop_durable(data, :indeterminate)
        {:error, reason} -> reject_commit(data, reason)
      end
    end
  end

  defp operation_result(:commit_hook, result, data) do
    cond do
      System.monotonic_time(:millisecond) >= data.active.effect_deadline ->
        finish_effects(data, :timed_out)

      result != :ok ->
        finish_effects(data, :failed)

      true ->
        data = update_in(data.active.commit_hooks, &tl/1)

        data =
          if data.active.commit_hooks == [] do
            Process.cancel_timer(data.active.effect_timer)

            %{
              data
              | active: %{
                  data.active
                  | effect_deadline: System.monotonic_time(:millisecond) + data.directive_timeout,
                    effect_timer:
                      Process.send_after(
                        self(),
                        {:effect_timeout, data.active.turn_id},
                        data.directive_timeout
                      )
                }
            }
          else
            data
          end

        next_effect(data)
    end
  end

  defp operation_result(:effect, result, data) do
    case Effects.settle(data.active, result, System.monotonic_time(:millisecond)) do
      :timed_out ->
        finish_effects(data, :timed_out)

      {:reply, signal} ->
        ReplyGate.deliver(data.active.requester, signal)
        next_effect(update_in(data.active.effect_index, &(&1 + 1)))

      :continue ->
        next_effect(update_in(data.active.effect_index, &(&1 + 1)))

      :failed ->
        finish_effects(data, :failed)
    end
  end

  defp operation_result(:settle, {:error, stage, reason}, data),
    do: Execution.cleanup(put_in(data.active.failure_stage, stage), {:error, reason})

  defp operation_result(:settle, {:ok, result, sends}, data),
    do: Execution.cleanup(put_in(data.active.topology_sends, sends), result)

  defp operation_result(kind, {:error, reason}, data) do
    Execution.cleanup(
      put_in(data.active.failure_stage, if(kind == :prepare, do: :preparing, else: :starting)),
      {:error, reason}
    )
  end

  defp prepare_durable_turn(data, prepared) do
    case Lifecycle.accept_continuation(data, prepared) do
      {:ok, receipt} ->
        data = %{
          data
          | server_turn: receipt,
            active: %{data.active | durable: true, persisted: true}
        }

        owner = self()

        Execution.durable_operation(:durable_prepare, data, fn ->
          Lifecycle.prepare_execution(data, receipt, owner)
        end)

      {:error, reason} ->
        Execution.cleanup(data, {:error, reason})
    end
  end

  defp durable_operation_result(:durable_accept, :ok, data) do
    case Execution.publish_durable_revision(data) do
      {:ok, data} -> data |> Execution.acknowledge_topology_acceptance() |> Execution.start_durable_worker()
      {:error, reason} -> stop_durable(data, reason)
    end
  end

  defp durable_operation_result(:durable_prepare, :ok, data) do
    if data.active.topology_acceptance do
      {_from, accepted} = data.active.topology_acceptance
      handoffs = %{data.topology_handoffs | accepted: accepted}

      Execution.durable_operation(:durable_accept, data, fn ->
        Lifecycle.save(data, data.agent, data.state_version + 1, data.state_version, data.server_turn,
          topology_handoffs: handoffs
        )
      end)
    else
      Execution.durable_write(:durable_accept, data, data.agent, data.server_turn)
    end
  end

  defp durable_operation_result(:durable_release, :ok, data) do
    case Execution.publish_durable_revision(data) do
      {:ok, %{active: %{cancel_waiters: [_ | _]}} = data} ->
        abort_turn(:effects, data, :cancelled)

      {:ok, data} ->
        handoff_transition(data)

      {:error, reason} ->
        stop_durable(data, reason)
    end
  end

  defp durable_operation_result(:durable_resume_intent, :ok, data) do
    case Execution.publish_durable_revision(data) do
      {:ok, %{active: %{resume_kind: :timer}} = data} ->
        Execution.start_durable_worker(data)

      {:ok, %{active: %{resume_input: input}} = data} ->
        Execution.durable_operation(:durable_input, data, fn -> Lifecycle.deliver_wait_input(data, input) end)

      {:error, reason} ->
        stop_durable(data, reason)
    end
  end

  defp durable_operation_result(:durable_start, {start, worker, id}, data) when start in [:ok, :halted] do
    active = %{
      data.active
      | worker: worker,
        worker_ref: Process.monitor(worker),
        worker_id: id,
        waits: [],
        wait_deadline: nil
    }

    case ServerSupervisor.remember_execution(data.activation_state, data.runner, id, worker) do
      # The restored Flow already halted. Settle it without another step.
      :ok when start == :halted ->
        Execution.settle_running_worker(%{data | active: active})

      :ok ->
        {:next_state, :running, %{data | active: active}, [{:next_event, :internal, :durable_advance}]}

      {:error, reason} ->
        stop_durable(%{data | active: active}, reason)
    end
  end

  defp durable_operation_result(:durable_start, {:waiting, waits, deadline}, data) do
    active = %{data.active | waits: waits, wait_deadline: deadline}
    resume_or_wait(%{data | active: active})
  end

  defp durable_operation_result(:durable_advance, {:waiting, waits, deadline}, data) do
    if data.active.worker_ref, do: Process.demonitor(data.active.worker_ref, [:flush])

    data =
      data
      |> put_in([:active, :worker], nil)
      |> put_in([:active, :worker_ref], nil)
      |> put_in([:active, :waits], waits)
      |> put_in([:active, :wait_deadline], deadline)

    Execution.durable_operation(:durable_suspend, data, fn ->
      Lifecycle.suspend_execution(data.runner, data.active.worker_id)
    end)
  end

  defp durable_operation_result(:durable_suspend, :ok, data) do
    ServerSupervisor.forget_execution(data.activation_state)
    resume_or_wait(data)
  end

  defp durable_operation_result(:durable_input, :ok, data), do: Execution.start_durable_worker(data)

  defp durable_operation_result(:durable_input, {:rejected, reason}, data) do
    wait_for_input(data, reason)
  end

  defp durable_operation_result(:durable_advance, :running, data) do
    pending = Map.get(data.active, :advance_pending, false)
    data = put_in(data.active.advance_pending, false)

    {:next_state, :running, data, if(pending, do: [{:next_event, :internal, :durable_advance}], else: [])}
  end

  defp durable_operation_result(:durable_advance, :complete, data),
    do: Execution.settle_running_worker(data)

  defp durable_operation_result(:durable_terminal, :ok, data) do
    case Execution.publish_durable_revision(data) do
      {:ok, data} ->
        data = put_in(data.active.durable_finalized, true)

        case data.active.durable_next do
          {:finish, result} -> finish(data, result)
          {:abort, phase, reason} -> abort_turn(phase, data, reason)
        end

      {:error, reason} ->
        stop_durable(data, reason)
    end
  end

  defp durable_operation_result(:durable_wait, :ok, data) do
    case Execution.publish_durable_revision(data) do
      {:ok, data} ->
        # A timeout message can arrive while the wait is being saved.
        if Execution.expired?(data.active), do: abort_turn(:waiting, data, :turn_timeout), else: enter_waiting(data)

      {:error, reason} ->
        stop_durable(data, reason)
    end
  end

  # The owned Worker's monitor provides the original stop reason.
  defp durable_operation_result(:durable_advance, {:error, :not_found}, %{active: %{worker_ref: ref}})
       when is_reference(ref),
       do: :keep_state_and_data

  defp durable_operation_result(:durable_advance, {:error, :non_portable_flow_output}, data) do
    Execution.cleanup(
      data,
      {:error, Projection.execution_error("Flow output is not portable data", :non_portable_flow_output)}
    )
  end

  defp durable_operation_result(_kind, {:error, reason}, data), do: stop_durable(data, reason)

  defp put_resume_result(receipt, %{active: %{resume_input: nil}}, _projected), do: receipt
  defp put_resume_result(receipt, _data, projected), do: Continuation.put_resume_result!(receipt, projected)

  defp maybe_retain_result(receipt, %{active: %{result_handoff: true}}, projected),
    do: Continuation.retain_result!(receipt, projected)

  defp maybe_retain_result(receipt, _data, _projected), do: receipt

  defp finish(
         %{active: %{persisted: true, durable_finalized: false}} = data,
         {:error, _} = result
       ) do
    projected =
      Projection.projected_turn_result(data, result, data.agent_revision, data.state_version + 1)

    receipt =
      data.server_turn
      |> Continuation.put_status!(:failed)
      |> put_resume_result(data, projected)
      |> maybe_retain_result(data, projected)

    data =
      data
      |> Map.put(:server_turn, receipt)
      |> put_in([:active, :durable_next], {:finish, result})

    Execution.durable_write(:durable_terminal, data, data.agent, receipt)
  end

  defp finish(
         %{active: active} = data,
         {:handoff, _candidate, instruction, _directives} = result
       )
       when not is_map_key(active, :handoff_receipt) do
    active = Map.merge(active, %{result: result, handoff_id: Jido.Id.uuid7()})

    Execution.operation(:prepare_handoff, %{data | active: active}, fn ->
      Lifecycle.accept_handoff(%{data | active: active}, instruction)
    end)
  end

  defp finish(
         %{
           active: %{turn_id: turn_id, result_handoff: true},
           server_turn: %{terminal_result: %{turn_id: turn_id}}
         } = data,
         {:error, _} = result
       ),
       do: finish_result(data, result)

  defp finish(
         %{persistence: persistence, active: %{result_handoff: true}} = data,
         {:error, _} = result
       )
       when persistence not in [nil, false] do
    storage = Execution.arm_storage_timer(data.active, :persistence_timeout, data.persistence_timeout)
    active = Map.merge(data.active, %{result: result, storage: storage})
    projected = Projection.projected_turn_result(data, result, data.agent_revision, data.state_version + 1)
    receipt = Continuation.retain_result!(data.server_turn, projected)
    data = %{data | server_turn: receipt, active: active}

    Execution.operation(:save, data, fn ->
      Lifecycle.save(
        data,
        data.agent,
        data.state_version + 1,
        data.state_version,
        receipt,
        agent_revision: data.agent_revision
      )
    end)
  end

  defp finish(data, result) when elem(result, 0) in [:ok, :handoff] do
    case PluginCallbacks.before_commit_specs(data.plugin_specs) do
      [] ->
        commit_candidate(data, result)

      [plugin] ->
        {candidate, _} = Projection.success_candidate_and_directives(result)
        storage = Execution.arm_storage_timer(data.active, :before_commit_timeout, data.commit_timeout)
        active = Map.merge(data.active, %{result: result, storage: storage})

        Execution.operation(:before_commit, %{data | active: active}, fn ->
          Plugin.before_commit(data, candidate, plugin)
        end)
    end
  end

  defp finish(data, result), do: finish_result(data, result)

  defp commit_candidate(data, result, change \\ nil)

  defp commit_candidate(%{persistence: persistence} = data, result, change)
       when persistence not in [nil, false] do
    {candidate, _} = Projection.success_candidate_and_directives(result)
    storage = Execution.arm_storage_timer(data.active, :persistence_timeout, data.persistence_timeout)
    active = Map.merge(data.active, %{result: result, storage: storage})
    receipt = commit_receipt(data, result)

    Execution.operation(:save, %{data | active: active}, fn ->
      opts = [plugin_write: change] ++ Execution.commit_topology_options(data)

      case Lifecycle.save(data, candidate, data.state_version + 1, data.state_version, receipt, opts) do
        :ok -> {:committed, receipt}
        {:error, {:rejected, reason}} when not is_nil(change) -> {:rejected, reason}
        error -> error
      end
    end)
  end

  defp commit_candidate(data, result, nil), do: publish_commit(data, result)

  defp commit_receipt(data, {:handoff, _, _, _}), do: data.active.handoff_receipt

  defp commit_receipt(data, result) do
    receipt =
      if data.active.persisted,
        do: Continuation.put_status!(data.server_turn, :completed),
        else: data.server_turn

    projected =
      Projection.projected_turn_result(
        data,
        result,
        data.agent_revision + 1,
        data.state_version + 1
      )

    receipt
    |> put_resume_result(data, projected)
    |> maybe_retain_result(data, projected)
  end

  defp reject_commit(data, reason),
    do: finish(put_in(data.active.failure_stage, :commit), {:error, reason})

  defp fault_durable(data, reason) do
    Execution.shutdown_operation(data.active.operation)

    case Map.get(data.active, :storage) do
      {timer, _deadline} when is_reference(timer) -> Process.cancel_timer(timer)
      _other -> :ok
    end

    Execution.cancel_timer(data.active)

    data =
      data
      |> put_in([:active, :operation], nil)
      |> put_in([:active, :result], {:error, reason})
      |> Activation.set_admission(:blocked)
      |> record_outcome(:indeterminate, :saving, false, 0)

    Activation.mark_reconciliation_required(data, reason)

    replies =
      Projection.accepted_reply(data, :uncertain) ++
        Projection.cancel_replies(data.active, {:error, :reconciliation_required})

    ReplyGate.done(data.active.requester)
    TraceContext.clear()

    {:next_state, :faulted, %{data | active: nil}, replies}
  end

  defp publish_commit(data, result) do
    {candidate, _directives} = Projection.success_candidate_and_directives(result)

    case ServerSupervisor.publish_checkpoint(
           data.activation_state,
           candidate,
           data.state_version + 1,
           data.agent_revision + 1
         ) do
      :ok ->
        handoffs = Execution.append_topology_sends(data.topology_handoffs, data.active.topology_sends)
        finish_result(%{data | topology_handoffs: handoffs}, result)

      {:error, reason} ->
        stop_failed(data, Projection.execution_error("Local checkpoint failed", reason), :checkpoint)
    end
  end

  defp publish_failed_result(data, result) do
    revision = data.state_version + 1

    case ServerSupervisor.publish_checkpoint(
           data.activation_state,
           data.agent,
           revision,
           data.agent_revision
         ) do
      :ok ->
        finish_result(%{data | state_version: revision, persistence_revision: revision}, result)

      {:error, reason} ->
        stop_failed(data, Projection.execution_error("Local checkpoint failed", reason), :checkpoint)
    end
  end

  @spec record_outcome(map(), atom(), atom(), boolean(), non_neg_integer()) :: map()
  def record_outcome(data, status, stage, committed, count) do
    active = data.active
    outcome = Lifecycle.outcome(active, data.state_version, status, stage, committed, count)

    metadata = %{
      status: AgentServerTelemetry.status(status),
      stage: if(committed, do: :commit, else: :evaluate),
      committed?: committed
    }

    measurements = %{
      state_version_before: active.start_version,
      state_version_after: data.state_version,
      directive_count: count
    }

    AgentServerTelemetry.settle_turn(active.span, metadata, measurements, committed, count)

    data
    |> Map.put(:last_outcome, outcome)
    |> put_in([:active, :outcome], outcome)
  end

  @spec record_effects(map(), atom()) :: map()
  def record_effects(data, status) do
    active = data.active
    outcome = Effects.outcome(active, data.state_version, status)

    AgentServerTelemetry.finish_effects(
      active.span,
      status,
      outcome.stage,
      active.effect_index,
      length(active.effects)
    )

    put_in(data.active.effect_outcome, outcome)
  end

  defp finish_result(data, result) do
    if data.active.topology_acceptance do
      {from, _accepted} = data.active.topology_acceptance
      :gen_statem.reply(from, result)
    end

    if data.active.durable and
         (data.active.durable_finalized or data.server_turn.status == :completed or Projection.handoff_result?(result)),
       do: Lifecycle.collect_execution(data)

    {next, status, stage, count} =
      apply_result(data, result)

    Execution.cancel_timer(data.active)

    next =
      next
      |> put_in([:active, :result], result)
      |> record_outcome(status, stage, status == :succeeded, count)

    finish_or_dispatch(next, result)
  end

  defp finish_or_dispatch(next, result) do
    case result do
      result when elem(result, 0) in [:ok, :handoff] ->
        {_candidate, directives} = Projection.success_candidate_and_directives(result)

        if directives != [] or PluginCallbacks.commit_specs(next.plugin_specs) != [],
          do: begin_effects(next, directives),
          else: complete_terminal(next)

      _ ->
        complete_terminal(next)
    end
  end

  defp apply_result(data, result) do
    case result do
      result when elem(result, 0) in [:ok, :handoff] ->
        {candidate, directives} = Projection.success_candidate_and_directives(result)

        {%{
           data
           | agent: candidate,
             state_version: data.state_version + 1,
             agent_revision: data.agent_revision + 1,
             persistence_revision:
               if(data.persistence in [nil, false],
                 do: nil,
                 else: data.state_version + 1
               )
         }, :succeeded, :commit, length(directives) + length(data.active.topology_sends)}

      {:error, reason} ->
        if is_nil(data.active.from),
          do:
            Logger.warning(
              "AgentServer cast turn failed: signal type #{data.active.signal_type}, " <>
                "reason #{inspect(Projection.log_reason(reason))}",
              agent_id: data.agent.id,
              turn_id: data.active.turn_id
            )

        status = Lifecycle.outcome_status(reason)
        {data, status, data.active.failure_stage || :cleaning, 0}
    end
  end

  defp begin_effects(data, directives) do
    {reply_signal, directives} = Projection.take_reply(directives)
    reply_signal = Projection.prepared_reply(reply_signal, Projection.effect_context(data))
    data = put_in(data.active.reply, reply_signal)
    active = data.active

    hooks = PluginCallbacks.commit_specs(Map.get(active, :commit_plugins, data.plugin_specs))
    timeout = if hooks == [], do: data.directive_timeout, else: data.commit_timeout
    timer_kind = if hooks == [], do: :effect_timeout, else: :commit_timeout

    replies =
      Projection.commit_replies(%{
        data
        | active: %{active | commit_hooks: hooks, effects: directives}
      })

    active = %{
      active
      | from: if(Projection.handoff_result?(active.result), do: active.from, else: nil),
        commit_hooks: hooks,
        cancel_waiters: [],
        effects: directives,
        effect_deadline: System.monotonic_time(:millisecond) + timeout,
        effect_timer: Process.send_after(self(), {timer_kind, active.turn_id}, timeout)
    }

    data = %{data | active: active}

    AgentServerTelemetry.start_effects(active.span, length(directives))

    {:next_state, :effects, data, replies ++ [{:next_event, :internal, :effect_next}]}
  end

  defp finish_effects(data, status) do
    Process.cancel_timer(data.active.effect_timer)
    data = record_effects(data, status)

    cond do
      Projection.handoff_result?(data.active.result) and status == :succeeded ->
        begin_handoff_release(data)

      Projection.handoff_result?(data.active.result) ->
        abort_turn(:effects, data, Projection.execution_error("Handoff predecessor effects failed", status))

      true ->
        Jido.Instance.Wake.complete(data.jido, data.agent_address, data.active.turn_id)
        ReplyGate.done(data.active.requester)
        TraceContext.clear()
        Activation.idle_transition(%{data | active: nil})
    end
  end

  defp complete_terminal(data) do
    Jido.Instance.Wake.complete(data.jido, data.agent_address, data.active.turn_id)

    if Projection.handoff_result?(data.active.result) do
      begin_handoff_release(data)
    else
      replies = Projection.accepted_reply(data) ++ Projection.cancel_replies(data.active, :ok)
      ReplyGate.done(data.active.requester)
      TraceContext.clear()
      Activation.idle_transition(%{data | active: nil}, replies)
    end
  end

  defp begin_handoff_release(data) do
    Execution.cancel_timer(data.active)
    {deadline, timer} = Execution.arm_turn_timer(data.active.turn_id, data.turn_timeout)
    active = %{data.active | deadline: deadline, timer: timer}

    Execution.operation(:release_handoff, %{data | active: active}, fn ->
      Execution.release_handoff(%{data | active: active})
    end)
  end

  defp handoff_transition(%{active: %{handoff_receipt: %{status: :released} = receipt}} = data) do
    Execution.cancel_timer(data.active)

    pending = %{
      receipt: receipt,
      from: data.active.from,
      requester: data.active.requester,
      active: data.active
    }

    send(self(), {:handoff_successor, receipt.id})
    TraceContext.clear()

    next = %{data | active: nil, pending_handoff: pending}
    {:next_state, :handoff_pending, Activation.cancel_idle(next)}
  end

  # The Flow can be past the Agent's saved input. A parallel timer can
  # also make it run before it suspends again. Check the exact wait in
  # both cases before replaying an input.
  defp resume_or_wait(%{active: %{resume_kind: :event, resume_input: input}} = data) do
    if Enum.any?(data.active.waits, &(&1.id == input.wait_id)) do
      Execution.durable_operation(:durable_input, data, fn -> Lifecycle.deliver_wait_input(data, input) end)
    else
      wait_for_input(data)
    end
  end

  defp resume_or_wait(data), do: wait_for_input(data)

  defp wait_for_input(data, error \\ nil) do
    # At a suspension the Flow owns the accepted input. Do not leave it
    # pending in the Agent receipt for the next activation.
    active = %{
      data.active
      | advance_pending: false,
        resume_input: nil,
        resume_kind: nil,
        wait_error: error
    }

    data = %{data | active: active, server_turn: Map.delete(data.server_turn, :resume)}

    case Execution.register_wakes(data) do
      :ok ->
        Execution.durable_write(:durable_wait, data, data.agent, data.server_turn)

      {:error, reason} ->
        stop_durable(data, reason)
    end
  end

  defp enter_waiting(data) do
    data = Activation.arm_idle(data)

    result =
      case data.active.wait_error do
        nil -> {:ok, Projection.turn_result(data, :waiting)}
        reason -> {:error, reason}
      end

    replies = Projection.reply(data.active.from, result)
    ReplyGate.done(data.active.requester)
    active = %{data.active | from: nil, requester: nil, wait_error: nil}

    {:next_state, :waiting, %{data | active: active}, replies ++ [{:next_event, :internal, :control_progress}]}
  end
end
