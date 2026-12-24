defmodule Jido.AgentServer.Worker.Control do
  @moduledoc false

  @topology_retry_ms 250

  require Logger

  alias Jido.AgentServer.{Lifecycle, Plugin, RegistrationGuard, ReplyGate, Snapshot, Topology}
  alias Jido.AgentServer.Plugin.Callbacks, as: PluginCallbacks
  alias Jido.AgentServer.Supervisor, as: ServerSupervisor
  alias Jido.AgentServer.Worker.{Activation, Execution, Options, Ownership, Projection, Turns}
  alias Jido.Telemetry.AgentServer, as: AgentServerTelemetry
  alias Jido.Trace.Context, as: TraceContext
  alias Runic.Runner

  @spec init_worker(Jido.Agent.t(), keyword()) :: :gen_statem.init_result(atom())
  def init_worker(agent, opts) do
    Process.flag(:trap_exit, true)
    Process.set_label({Jido.AgentServer, agent.id})
    runner = Keyword.fetch!(opts, :runner)

    case register_instance(agent.id, opts) do
      {:ok, monitors, owner} -> init_registered(agent, runner, opts, monitors, owner)
      {:error, reason} -> {:stop, reason}
    end
  end

  @spec bootstrap_timeout(map()) :: :persistence_timeout | :readiness_timeout
  def bootstrap_timeout(%{bootstrap: %{kind: :persistence}}), do: :persistence_timeout
  def bootstrap_timeout(_data), do: :readiness_timeout

  defp suspended_hibernation?(%{
         control: %{kind: :hibernate},
         active: %{worker: nil, operation: nil, waits: [_ | _]}
       }),
       do: true

  defp suspended_hibernation?(_data), do: false

  @spec handle_bootstrap_result(term(), map()) :: :gen_statem.event_handler_result(atom())
  def handle_bootstrap_result(result, data) do
    Execution.complete_task(data.bootstrap.task)
    Process.cancel_timer(data.bootstrap.timer)

    if System.monotonic_time(:millisecond) >= data.bootstrap.deadline do
      {:stop, {:shutdown, bootstrap_timeout(data)}, data}
    else
      finish_bootstrap(result, data)
    end
  end

  @spec control_caller?(:gen_statem.from(), map()) :: boolean()
  def control_caller?(from, data) do
    {caller, _} = from

    Lifecycle.reentrant?({:call, from}, data) or Lifecycle.bootstrap_caller?(from, data) or
      Enum.any?([data.parent_effect, data.control], fn operation ->
        operation != nil and operation.task != nil and
          Lifecycle.owned_process?(caller, operation.task.pid, [], 0)
      end)
  end

  @spec handle_control_request(:gen_statem.from(), term(), :finish | :cancel, non_neg_integer(), atom(), map()) ::
          :gen_statem.event_handler_result(atom())
  def handle_control_request(from, kind, policy, timeout, phase, data) do
    cond do
      control_caller?(from, data) ->
        {:keep_state_and_data, Projection.reply(from, {:error, :reentrant_turn})}

      phase in [:restoring, :initializing] ->
        {:keep_state_and_data, Projection.reply(from, {:error, :not_ready})}

      data.control != nil or match?({:checkpoint, _, _, _}, data.topology_delivery) ->
        {:keep_state_and_data, Projection.reply(from, {:error, :control_in_progress})}

      data.admission_mode == :blocked ->
        {:keep_state_and_data, Projection.reply(from, {:error, :unsafe_resume})}

      kind == :hibernate and data.persistence in [nil, false] ->
        {:keep_state_and_data, Projection.reply(from, Lifecycle.error(:persistence_not_configured, true))}

      true ->
        begin_control(phase, data, kind, from, policy, timeout)
    end
  end

  @spec handle_resume(:gen_statem.from(), atom(), map()) :: :gen_statem.event_handler_result(atom())
  def handle_resume(from, phase, data) do
    result =
      cond do
        control_caller?(from, data) -> {:error, :reentrant_turn}
        phase in [:restoring, :initializing] -> {:error, :not_ready}
        data.admission_mode == :blocked -> {:error, :unsafe_resume}
        data.control != nil or not Activation.settled?(data) -> {:error, :not_quiescent}
        true -> :ok
      end

    if result == :ok do
      data = data |> Activation.set_admission(:open) |> Activation.arm_idle()

      {:keep_state, data,
       Projection.reply(from, {:ok, Projection.public_status(phase, data)}) ++
         Activation.topology_delivery_actions(data)}
    else
      {:keep_state_and_data, Projection.reply(from, result)}
    end
  end

  @spec begin_control(atom(), map(), term(), :gen_statem.from() | nil, :finish | :cancel, non_neg_integer()) ::
          :gen_statem.event_handler_result(atom())
  def begin_control(phase, data, kind, from, policy, timeout) do
    token = make_ref()

    control = %{
      kind: kind,
      from: from,
      prior: data.admission_mode,
      token: token,
      timer: Process.send_after(self(), {:control_timeout, token}, timeout),
      deadline: System.monotonic_time(:millisecond) + timeout,
      task: nil
    }

    data = data |> Activation.cancel_idle() |> Activation.set_admission(:quiescing) |> Map.put(:control, control)

    {postponed, replies} =
      Enum.reduce(data.postponed, {data.postponed, []}, fn
        {_token, :rejected}, acc ->
          acc

        {token, {type, gate}}, {postponed, replies} ->
          ReplyGate.done(gate)

          next_replies =
            case Turns.turn_rejection(type, :quiesced, data) do
              [] -> replies
              [reply_action] -> [reply_action | replies]
            end

          {Map.put(postponed, token, :rejected), next_replies}
      end)

    replies = Enum.reverse(replies)
    data = %{data | postponed: postponed}
    progress = replies ++ [{:next_event, :internal, :control_progress}]

    if policy == :cancel and data.active != nil and phase not in [:saving, :effects] do
      case Turns.abort_turn(phase, data, :cancelled) do
        {:next_state, next_phase, next} -> {:next_state, next_phase, next, progress}
        {:keep_state, next} -> {:keep_state, next, progress}
      end
    else
      # Reject waiting callers now. OTP drains their postponed events on the
      # next phase change; resume waits for that drain before opening admission.
      if kind == :hibernate,
        do: {:next_state, :passivating, data, progress},
        else: {:keep_state, data, progress}
    end
  end

  @spec control_progress(map()) :: :gen_statem.event_handler_result(atom())
  def control_progress(data) do
    cond do
      data.control != nil and System.monotonic_time(:millisecond) >= data.control.deadline ->
        control_timeout(data)

      data.admission_mode == :quiescing and
          (Activation.settled?(data) or suspended_hibernation?(data)) ->
        finish_quiescing(data)

      true ->
        :keep_state_and_data
    end
  end

  defp finish_quiescing(data) do
    case data.control do
      nil ->
        {:keep_state, Activation.set_admission(data, :quiesced)}

      %{kind: :quiesce} = control ->
        Process.cancel_timer(control.timer)
        data = data |> Activation.set_admission(:quiesced) |> Map.put(:control, nil)

        {:keep_state, data, Projection.reply(control.from, {:ok, Projection.public_status(:quiesced, data)})}

      %{kind: {:stop, reason}} = control ->
        Process.cancel_timer(control.timer)
        replies = Projection.reply(control.from, {:ok, Snapshot.new(data)})
        {:stop_and_reply, reason, replies, %{data | control: nil}}

      %{task: nil} ->
        persist_quiesced(data)

      _ ->
        :keep_state_and_data
    end
  end

  defp persist_quiesced(data) do
    # Recovery must not reopen an interrupted writer. Keep this marker
    # before starting storage, including the write-before-reply window.
    Activation.persist_admission(data.activation_state, :blocked)

    deadline =
      min(
        data.control.deadline,
        System.monotonic_time(:millisecond) + data.persistence_timeout
      )

    Process.cancel_timer(data.control.timer)

    timer =
      Process.send_after(
        self(),
        {:control_timeout, data.control.token},
        Execution.remaining_wait(deadline)
      )

    task =
      Task.async(fn ->
        Lifecycle.save(
          data,
          data.agent,
          data.state_version,
          data.state_version,
          data.server_turn
        )
      end)

    next = %{
      data
      | control: %{data.control | task: task, timer: timer, deadline: deadline}
    }

    if suspended_hibernation?(data),
      do: {:next_state, :hibernating, next},
      else: {:keep_state, next}
  end

  @spec control_timeout(map()) :: :gen_statem.event_handler_result(atom())
  def control_timeout(data) do
    cond do
      data.control.task ->
        Task.shutdown(data.control.task, :brutal_kill)
        control_failed(data, :indeterminate, false)

      data.control.kind == :hibernate and data.active == nil ->
        control_failed(data, :quiesce_timeout, true)

      true ->
        result =
          if data.control.kind == :hibernate,
            do: Lifecycle.error(:quiesce_timeout, true),
            else: {:error, :quiesce_timeout}

        replies = Projection.reply(data.control.from, result)
        {:keep_state, %{data | control: nil}, replies ++ [{:next_event, :internal, :control_progress}]}
    end
  end

  @spec control_failed(map(), term(), boolean()) :: :gen_statem.event_handler_result(atom())
  def control_failed(data, reason, safe?) do
    control = data.control
    Process.cancel_timer(control.timer)
    mode = failure_mode(control, safe?)
    data = data |> Activation.set_admission(mode) |> Map.put(:control, nil)
    replies = Projection.reply(control.from, Lifecycle.error(reason, safe?))

    cond do
      data.active && data.active.waits != [] ->
        if safe? and Execution.expired?(data.active), do: send(self(), {:turn_timeout, data.active.turn_id})

        {:next_state, :waiting, Activation.arm_idle(data), replies}

      control.kind == :hibernate and data.active == nil ->
        Activation.idle_transition(data, replies)

      true ->
        {:keep_state, Activation.arm_idle(data), replies}
    end
  end

  defp failure_mode(_control, false), do: :blocked
  defp failure_mode(%{prior: :open, from: from}, true) when not is_nil(from), do: :open
  defp failure_mode(_control, true), do: :quiesced

  @spec handle_control_task_result(term(), map()) :: :gen_statem.event_handler_result(atom())
  def handle_control_task_result(result, data) do
    Execution.complete_task(data.control.task)

    case Lifecycle.write_result(result, data.control.deadline) do
      :ok ->
        Process.cancel_timer(data.control.timer)
        # The caller installs its monitor before requesting save. Reply only
        # after save; it confirms the activation DOWN before returning success.
        replies = Projection.reply(data.control.from, :saved)
        {:stop_and_reply, {:shutdown, :hibernate}, replies, %{data | control: nil}}

      {:error, reason} ->
        control_failed(data, reason, Lifecycle.resumable?(reason))
    end
  end

  @spec handle_idle_timeout(atom(), map()) :: :gen_statem.event_handler_result(atom())
  def handle_idle_timeout(:idle, data) do
    data = %{data | idle_timer: nil}

    if data.admission_mode == :open and Activation.settled?(data) do
      case data.idle_policy do
        :stop ->
          {:stop, {:shutdown, :idle_timeout}, data}

        :hibernate ->
          begin_control(:idle, data, :hibernate, nil, :finish, data.persistence_timeout)
      end
    else
      :keep_state_and_data
    end
  end

  def handle_idle_timeout(:waiting, data) do
    data = %{data | idle_timer: nil}

    if data.admission_mode == :open and Activation.safe_residency_idle?(data) do
      begin_control(:waiting, data, :hibernate, nil, :finish, data.persistence_timeout)
    else
      :keep_state_and_data
    end
  end

  @spec start_topology_delivery(map()) :: {:keep_state, map()}
  def start_topology_delivery(%{topology_handoffs: %{outbox: [send | _]}} = data) do
    task = Task.async(fn -> Topology.deliver_handoff(data.jido, data.agent_address, send) end)
    {:keep_state, %{data | topology_delivery: {:sending, task}}}
  end

  @spec start_topology_checkpoint(map()) :: {:next_state, :saving, map(), [:gen_statem.action()]}
  def start_topology_checkpoint(data) do
    [_accepted | pending] = data.topology_handoffs.outbox
    handoffs = %{data.topology_handoffs | outbox: pending}
    deadline = System.monotonic_time(:millisecond) + data.persistence_timeout

    task =
      Task.async(fn ->
        Lifecycle.save(data, data.agent, data.state_version + 1, data.state_version, data.server_turn,
          topology_handoffs: handoffs
        )
      end)

    next = %{data | topology_delivery: {:checkpoint, task, deadline, handoffs}}
    {:next_state, :saving, next, [{{:timeout, :topology_checkpoint}, data.persistence_timeout, task.ref}]}
  end

  @spec handle_topology_delivery_result(atom(), term(), Task.t(), map()) ::
          {:keep_state, map(), [:gen_statem.action()]}
  def handle_topology_delivery_result(phase, result, task, data) do
    Execution.complete_task(task)

    case result do
      :accepted ->
        settle_topology_delivery(phase, data)

      {:discard, reason} ->
        settle_topology_delivery(phase, %{data | topology_last_failure: reason})

      {:error, reason} when reason in [:topology_receiver_busy, :topology_receiver_unavailable, :admission_timeout] ->
        retry_topology_delivery(data, reason)

      {:error, :topology_receipt_capacity} ->
        retry_topology_delivery(data, :topology_receipt_capacity, 5_000)

      _rejected ->
        retry_topology_delivery(data, :topology_receiver_rejected, 5_000)
    end
  end

  @spec retry_topology_delivery(map(), term(), non_neg_integer()) ::
          {:keep_state, map(), [:gen_statem.action()]}
  def retry_topology_delivery(data, reason, delay \\ @topology_retry_ms) do
    {:keep_state, %{data | topology_delivery: :scheduled, topology_last_failure: reason},
     [{{:timeout, :topology_delivery}, delay, :ready}]}
  end

  @spec handle_topology_checkpoint_result(term(), Task.t(), integer(), map(), map()) ::
          :gen_statem.event_handler_result(atom())
  def handle_topology_checkpoint_result(result, task, deadline, handoffs, data) do
    Execution.complete_task(task)

    with :ok <- Lifecycle.write_result(result, deadline),
         {:ok, next} <- Execution.publish_durable_revision(data) do
      Activation.idle_transition(
        %{next | topology_handoffs: handoffs, topology_delivery: nil},
        [{{:timeout, :topology_checkpoint}, :cancel}]
      )
    else
      {:error, reason} -> topology_checkpoint_failed(data, reason)
    end
  end

  # A Store rejection guarantees that the write did not start. The receiver
  # has already accepted this ID, so retry only the sender checkpoint.
  @spec topology_checkpoint_failed(map(), term()) :: :gen_statem.event_handler_result(atom())
  def topology_checkpoint_failed(data, {:rejected, _reason}) do
    Activation.idle_transition(%{data | topology_delivery: :scheduled}, [
      {{:timeout, :topology_checkpoint}, :cancel},
      {{:timeout, :topology_delivery}, @topology_retry_ms, :acknowledged}
    ])
  end

  def topology_checkpoint_failed(data, reason) do
    Activation.mark_reconciliation_required(data, reason)
    next = data |> Activation.set_admission(:blocked) |> Map.put(:topology_delivery, nil)
    {:next_state, :faulted, next, [{{:timeout, :topology_checkpoint}, :cancel}]}
  end

  # A connection destination can be mid-restart. Treat this as a failed effect,
  # as a root output does. No Turn owns this delivery.
  @spec topology_delivery_failed(map(), Jido.Signal.t(), term()) :: map()
  def topology_delivery_failed(data, signal, reason) do
    Logger.warning(
      "AgentServer topology delivery failed: signal type #{signal.type}, " <>
        "reason #{inspect(Projection.log_reason(reason))}",
      agent_id: data.agent.id
    )

    data
  end

  @spec terminate(atom(), map()) :: :ok
  def terminate(phase, data) do
    Activation.cancel_idle(data)

    cancel_background_work(data)

    if data.active do
      terminate_turn(phase, data)
    end

    TraceContext.clear()
    AgentServerTelemetry.lifecycle(:stop, data.agent.id)
    :ok
  end

  defp terminate_turn(phase, data) do
    Execution.shutdown_operation(data.active.operation)

    if phase == :effects and is_nil(data.active.effect_outcome),
      do: Turns.record_effects(data, :indeterminate)

    unless data.active.outcome do
      Turns.record_outcome(data, :indeterminate, phase, false, 0)
    end

    # Runic also stops owned execution after abrupt owner death.
    try do
      Runner.cancel(data.runner, data.active.worker_id)
    catch
      :exit, _ -> :ok
    end
  end

  defp cancel_background_work(data) do
    if data.control do
      Process.cancel_timer(data.control.timer)
      if data.control.task, do: Task.shutdown(data.control.task, :brutal_kill)
    end

    if data.parent_effect do
      Process.cancel_timer(data.parent_effect.timer)
      Task.shutdown(data.parent_effect.task, :brutal_kill)
    end

    case data.topology_delivery do
      {:sending, task} -> Task.shutdown(task, :brutal_kill)
      {:checkpoint, task, _, _} -> Task.shutdown(task, :brutal_kill)
      _ -> :ok
    end

    if data.bootstrap do
      Process.cancel_timer(data.bootstrap.timer)
      Task.shutdown(data.bootstrap.task, :brutal_kill)
    end
  end

  defp settle_topology_delivery(phase, data) do
    data = %{data | topology_delivery: :acknowledged}
    actions = if phase == :idle, do: Activation.topology_delivery_actions(data), else: []
    {:keep_state, data, actions}
  end

  defp register_instance(id, opts) do
    case opts[:jido] do
      nil ->
        {:ok, %{}, nil}

      jido ->
        register_dependencies(jido, id, opts)
    end
  catch
    :exit, _ -> {:error, :instance_unavailable}
  end

  defp register_dependencies(jido, id, opts) do
    registry = Jido.Instance.Names.registry(jido)
    key = RegistrationGuard.registry_key(id, opts[:partition])

    dependencies =
      for name <- [jido, registry, Jido.Instance.Names.registration_guard(jido)],
          do: {name, Process.whereis(name)}

    with :ok <- Jido.Instance.Cluster.require_managed_activation(jido),
         {:ok, owner} <- Options.cluster_owner(jido),
         true <- Enum.all?(dependencies, fn {_name, pid} -> is_pid(pid) end),
         [{root, {:activation, activation_id}}] <- Registry.lookup(registry, key),
         true <- root == opts[:activation],
         true <- activation_id == opts[:activation_id] do
      monitors = Map.new(dependencies, fn {name, pid} -> {Process.monitor(pid), {name, pid}} end)
      {:ok, monitors, owner}
    else
      {:error, _reason} = error -> error
      _ -> {:error, :instance_unavailable}
    end
  end

  defp init_registered(agent, runner, opts, monitors, cluster_owner) do
    AgentServerTelemetry.lifecycle(:start, agent.id)
    runner_pid = Process.whereis(runner)

    {:ok, specs} =
      Jido.Plugin.Normalizer.normalize_runtime(
        Jido.Agent.Plugin.declarations(agent),
        opts[:plugin_runtime_options]
      )

    data =
      Map.merge(Map.new(Lifecycle.runtime_keys(), &{&1, Keyword.fetch!(opts, &1)}), %{
        agent: agent,
        agent_address: Options.agent_address(agent, opts),
        agent_activation_id: Keyword.fetch!(opts, :activation_id),
        agent_revision: Keyword.get(opts, :agent_revision, Keyword.get(opts, :state_version, 0)),
        persistence_revision:
          if(opts[:persistence] in [nil, false],
            do: nil,
            else: Keyword.get(opts, :state_version, 0)
          ),
        runner: runner,
        jido: opts[:jido],
        cluster_owner: cluster_owner,
        partition: opts[:partition],
        instance_monitors: monitors,
        plugin_specs: specs,
        plugin_refs: %{},
        activation: opts[:activation],
        activation_state: opts[:activation_state],
        generation: make_ref(),
        parent: Ownership.monitor_parent(opts[:activation_state]),
        parent_effect: nil,
        child_monitors: Ownership.monitor_children(opts[:activation_state]),
        bootstrap: nil,
        ready_waiters: [],
        runner_ref: Process.monitor(runner_pid),
        runner_pid: runner_pid,
        state_version: Keyword.get(opts, :state_version, 0),
        active: nil,
        server_turn: nil,
        topology_handoffs: Jido.Persistence.Record.empty_topology_handoffs(),
        topology_delivery: nil,
        topology_last_failure: nil,
        pending_handoff: nil,
        postponed: %{},
        admission_mode: Activation.admission_mode(opts[:activation_state]),
        control: nil,
        idle_timer: nil,
        last_outcome: nil
      })

    if data.persistence in [nil, false] do
      initialize_plugins(data)
    else
      mode = Lifecycle.persistence_mode(data.activation_state, data.persistence_mode)
      bootstrap(data, :persistence, data.persistence_timeout, fn -> Lifecycle.start(data, mode) end)
    end
  end

  defp initialize_plugins(data) do
    case Jido.Agent.Topology.bind(data.agent, data.agent.state, &Jido.Agent.Validation.resolve/2) do
      {:ok, _members} ->
        agent = data.agent

        {:ok, specs} =
          Jido.Plugin.Normalizer.normalize_runtime(
            Jido.Agent.Plugin.declarations(agent),
            data.plugin_runtime_options
          )

        if data.activation_state,
          do:
            Lifecycle.restore(
              data.activation_state,
              agent,
              data.state_version,
              data.agent_revision
            )

        initialize_bound_plugins(%{data | agent: agent, plugin_specs: specs})

      {:error, reason} ->
        {:stop, reason}
    end
  end

  defp initialize_bound_plugins(data) do
    case PluginCallbacks.before_commit_specs(data.plugin_specs) do
      [] ->
        start_bound_plugins(data)

      [%{agent: %{state_key: key}}] when not is_nil(key) ->
        start_bound_plugins(data)

      _ ->
        {:stop, :before_commit_requires_one_state_owner}
    end
  end

  defp start_bound_plugins(data) do
    if not Jido.Agent.Topology.empty?(data.agent.topology) or
         Topology.buses(data.agent) != [] or
         ServerSupervisor.execution(data.activation_state) != nil or
         Enum.any?(data.plugin_specs, &match?(%{agent_server: %{runtime?: true}}, &1)) do
      owner = self()

      bootstrap(data, :plugins, data.readiness_timeout, fn ->
        bootstrap_plugins(data, owner)
      end)
    else
      replies = Enum.flat_map(data.ready_waiters, &Projection.reply(&1, :ok))

      {:next_state, :idle, next, actions} =
        Activation.idle_transition(%{data | bootstrap: nil, ready_waiters: []}, replies)

      {:ok, :idle, next, actions}
    end
  end

  defp bootstrap_plugins(data, owner) do
    runtime = Map.put(data, :owner, owner)

    with :ok <- ServerSupervisor.close_execution(data.activation_state),
         :ok <- Topology.validate(runtime.agent),
         {:ok, refs} <- Plugin.bootstrap(data, owner),
         {:ok, _} <- Topology.reconcile(runtime),
         do: {:ok, refs}
  end

  defp bootstrap(data, kind, timeout, fun) do
    token = make_ref()
    deadline = System.monotonic_time(:millisecond) + timeout
    timer = Process.send_after(self(), {:readiness_timeout, token}, timeout)
    task = Task.async(fun)
    boot = %{task: task, token: token, timer: timer, deadline: deadline, kind: kind}
    phase = if kind == :persistence, do: :restoring, else: :initializing
    {:ok, phase, %{data | bootstrap: boot}}
  end

  defp finish_bootstrap(
         {:ok, agent, revision, agent_revision, config, turn, handoffs, cleanup_ids},
         %{bootstrap: %{kind: :persistence}} = data
       ) do
    Lifecycle.restore(data.activation_state, agent, revision, agent_revision)

    {:ok, specs} =
      Jido.Plugin.Normalizer.normalize_runtime(
        Jido.Agent.Plugin.declarations(agent),
        data.plugin_runtime_options
      )

    data = %{
      data
      | agent: agent,
        plugin_specs: specs,
        state_version: revision,
        agent_revision: agent_revision,
        persistence_revision: revision,
        persistence: config,
        server_turn: turn,
        topology_handoffs: handoffs,
        bootstrap: nil
    }

    _ = Lifecycle.retry_execution_cleanup(data, cleanup_ids)

    case initialize_plugins(data) do
      {:ok, phase, next} -> {:next_state, phase, next}
      {:ok, phase, next, actions} -> {:next_state, phase, next, actions}
      {:stop, reason} -> finish_bootstrap({:error, reason}, data)
    end
  end

  defp finish_bootstrap({:ok, refs}, %{bootstrap: %{kind: :plugins}} = data) do
    replies = Enum.flat_map(data.ready_waiters, &Projection.reply(&1, :ok))
    Activation.idle_transition(%{data | bootstrap: nil, plugin_refs: refs, ready_waiters: []}, replies)
  end

  defp finish_bootstrap({:error, reason}, data) do
    # A Plugin or topology start fails after Lifecycle.start/2 has returned.
    Lifecycle.record_start_failure(reason, [data.activation, self()])
    {:stop, {:shutdown, reason}, data}
  end
end
