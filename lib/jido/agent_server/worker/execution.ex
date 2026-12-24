defmodule Jido.AgentServer.Worker.Execution do
  @moduledoc false

  @topology_receipt_limit 16_384

  alias Jido.Agent
  alias Jido.Agent.Runner, as: AgentRunner
  alias Jido.AgentServer.{Command, Effects, Lifecycle, Plugin}
  alias Jido.AgentServer.Supervisor, as: ServerSupervisor
  alias Jido.AgentServer.Worker.Projection
  alias Jido.Trace.Context, as: TraceContext
  alias Runic.Identity.CanonicalError
  alias Runic.Runner

  @operation_phases %{
    prepare: :preparing,
    restore_turn: :preparing,
    restore_handoff: :preparing,
    prepare_handoff: :preparing,
    release_handoff: :preparing,
    durable_prepare: :saving,
    durable_accept: :saving,
    durable_release: :saving,
    durable_resume_intent: :saving,
    durable_start: :starting,
    durable_advance: :running,
    durable_terminal: :saving,
    durable_wait: :saving,
    durable_suspend: :starting,
    durable_input: :starting,
    start: :starting,
    execute: :starting,
    settle: :settling,
    cleanup: :cleaning,
    save: :saving,
    before_commit: :saving,
    commit_hook: :effects,
    effect: :effects
  }

  @spec operation(atom(), map(), (-> term())) :: {:next_state, atom(), map()}
  def operation(kind, data, fun), do: start_operation(kind, data, fun, nil)

  @spec durable_operation(atom(), map(), (-> term())) :: {:next_state, atom(), map()}
  def durable_operation(kind, data, fun), do: start_operation(kind, data, fun, data.persistence_timeout)

  defp start_operation(kind, data, fun, timeout) do
    phase = Map.fetch!(@operation_phases, kind)
    captured = TraceContext.capture()
    task = Task.async(fn -> TraceContext.with_context(captured, fun) end)
    storage_timeout = arm_operation_timeout(task.ref, timeout)
    operation = %{kind: kind, task: task, storage_timeout: storage_timeout}
    {:next_state, phase, put_in(data.active.operation, operation)}
  end

  defp arm_operation_timeout(_ref, nil), do: nil

  defp arm_operation_timeout(ref, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout
    timer = Process.send_after(self(), {:durable_storage_timeout, ref}, deadline, abs: true)
    {timer, deadline}
  end

  @spec complete_operation(map()) :: :ok | :expired
  def complete_operation(%{task: task, storage_timeout: storage_timeout}) do
    complete_task(task)

    case storage_timeout do
      nil ->
        :ok

      {timer, deadline} ->
        Process.cancel_timer(timer)
        if System.monotonic_time(:millisecond) >= deadline, do: :expired, else: :ok
    end
  end

  @spec shutdown_operation(map() | nil) :: :ok | {:ok, term()} | {:exit, term()} | nil
  def shutdown_operation(nil), do: :ok

  def shutdown_operation(%{task: task, storage_timeout: storage_timeout}) do
    if storage_timeout, do: Process.cancel_timer(elem(storage_timeout, 0))
    Task.shutdown(task, :brutal_kill)
  end

  @spec cancel_timer(map()) :: :ok | non_neg_integer() | false
  def cancel_timer(%{timer: nil}), do: :ok
  def cancel_timer(active), do: Process.cancel_timer(active.timer)

  @spec remaining_wait(:infinity | integer()) :: timeout()
  def remaining_wait(:infinity), do: :infinity
  def remaining_wait(deadline), do: max(0, deadline - System.monotonic_time(:millisecond))

  @spec complete_task(Task.t()) :: :ok
  def complete_task(task) do
    Process.demonitor(task.ref, [:flush])
    Process.unlink(task.pid)
    :ok
  end

  @spec expired?(map()) :: boolean()
  def expired?(%{deadline: :infinity}), do: false
  def expired?(active), do: System.monotonic_time(:millisecond) >= active.deadline

  @spec arm_turn_timer(String.t(), timeout()) :: {:infinity, nil} | {integer(), reference()}
  def arm_turn_timer(_turn_id, :infinity), do: {:infinity, nil}

  def arm_turn_timer(turn_id, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout
    timer = Process.send_after(self(), {:turn_timeout, turn_id}, min(timeout, Lifecycle.max_timeout()))
    {deadline, timer}
  end

  @spec arm_storage_timer(map(), atom(), non_neg_integer()) :: {reference(), integer()}
  def arm_storage_timer(active, event_tag, timeout) do
    cancel_timer(active)
    deadline = System.monotonic_time(:millisecond) + timeout
    timer = Process.send_after(self(), {event_tag, active.turn_id}, timeout)
    {timer, deadline}
  end

  @spec durable_write(atom(), map(), Agent.t(), term()) :: {:next_state, atom(), map()}
  def durable_write(kind, data, agent, receipt) do
    durable_operation(kind, data, fn ->
      Lifecycle.save(data, agent, data.state_version + 1, data.state_version, receipt)
    end)
  end

  @spec publish_durable_revision(map()) ::
          {:ok, map()} | {:error, :checkpoint_conflict | :checkpoint_unavailable}
  def publish_durable_revision(data) do
    case ServerSupervisor.publish_checkpoint(
           data.activation_state,
           data.agent,
           data.state_version + 1,
           data.agent_revision
         ) do
      :ok ->
        revision = data.state_version + 1
        {:ok, %{data | state_version: revision, persistence_revision: revision}}

      error ->
        error
    end
  end

  @spec start_durable_worker(map()) :: {:next_state, atom(), map()}
  def start_durable_worker(data) do
    data = put_in(data.active.worker_id, Lifecycle.execution_identity(data))
    owner = self()
    hooks = Lifecycle.execution_hooks(Keyword.get(data.exec_opts, :hooks, []), TraceContext.get())
    policy = Lifecycle.execution_policy(data.exec_opts)

    durable_operation(:durable_start, data, fn ->
      Lifecycle.start_execution(data, owner, hooks, policy)
    end)
  end

  @spec durable_advance(map()) :: {:next_state, atom(), map()} | {:keep_state, map()}
  def durable_advance(%{active: %{operation: nil} = active} = data) do
    durable_operation(:durable_advance, data, fn ->
      advance_owned_execution(data.runner, active.worker_id, active.worker)
    end)
  end

  def durable_advance(data), do: {:keep_state, put_in(data.active.advance_pending, true)}

  @spec cleanup(map(), term()) :: {:next_state, atom(), map()}
  def cleanup(data, result) do
    runner = data.runner
    id = data.active.worker_id
    worker = data.active.worker

    operation(:cleanup, put_in(data.active.result, result), fn ->
      # This local supervisor barrier waits for any start_child request sent
      # by the stopped startup task. No new startup task can follow it.
      DynamicSupervisor.which_children(Module.concat(runner, WorkerSupervisor))

      case Runner.lookup(runner, id) do
        nil when is_nil(worker) -> :ok
        nil -> {:error, :worker_lost_before_cleanup}
        _worker -> Runner.cancel(runner, id)
      end
    end)
  end

  @spec settle_running_worker(map()) :: {:next_state, atom(), map()}
  def settle_running_worker(data) do
    active = data.active
    runner = data.runner

    config =
      data
      |> Map.take([
        :max_directives_per_turn,
        :default_dispatch,
        :jido,
        :plugin_specs,
        :plugin_refs,
        :agent,
        :activation,
        :activation_state,
        :parent,
        :runner,
        :partition,
        :persistence
      ])
      |> Map.merge(%{requester: active.requester, durable: active.durable})

    context = Map.merge(Projection.effect_context(data), Map.take(data, [:persistence, :agent_address]))
    operation(:settle, data, fn -> settle_worker(runner, active, config, context) end)
  end

  @spec prepare_turn(Agent.t(), Jido.Signal.t(), map(), map()) ::
          {:ok, AgentRunner.Prepared.t()} | {:error, term()}
  def prepare_turn(agent, signal, context, data) do
    with {:ok, admitted} <- admit_turn(agent, signal, context, data),
         {:ok, prepared} <- AgentRunner.prepare_admitted(admitted, signal, [], data.plugin_specs) do
      {:ok, prepared}
    else
      {:error, _stage, reason} -> {:error, reason}
      {:error, _} = error -> error
    end
  end

  @spec release_handoff(map()) ::
          {:ok, Jido.Durable.Continuation.released_handoff()} | {:error, term()}
  def release_handoff(data) do
    receipt = data.active.handoff_receipt
    signal = receipt.signal
    context = receipt.context

    with {:ok, admitted} <- admit_turn(data.agent, signal, context, data),
         {:ok, prepared} <-
           AgentRunner.prepare_admitted_handoff(
             admitted,
             signal,
             receipt.instruction,
             [],
             data.plugin_specs
           ),
         {:ok, released} <- Lifecycle.release_handoff(data, receipt, prepared) do
      {:ok, released}
    else
      {:error, _stage, reason} -> {:error, reason}
      {:error, _} = error -> error
    end
  end

  @spec start_runic_worker(module(), term(), pid(), AgentRunner.Prepared.t(), keyword(), atom()) ::
          {:ok, pid(), term(), map()} | {:error, term()}
  def start_runic_worker(runner, id, owner, prepared, exec_opts, kind) do
    instruction = prepared.instruction

    with {:ok, input} <- execution_input(instruction, kind),
         {:ok, workflow} <- Jido.Exec.compile(%{instruction | context: %{}}, []),
         :ok <- Jido.Exec.Node.Wait.validate_host(workflow),
         {:ok, worker} <-
           Runner.start_workflow(runner, id, workflow,
             owner: owner,
             max_concurrency: Keyword.get(exec_opts, :max_concurrency, 1),
             checkpoint_strategy: :manual,
             runnable_order: &execution_order/1,
             hooks: Lifecycle.execution_hooks(Keyword.get(exec_opts, :hooks, []), TraceContext.get()),
             on_complete: fn ^id, _workflow -> send(owner, {:worker_complete, id}) end
           ) do
      {:ok, worker, input, instruction.context}
    end
  end

  @spec topology_acceptance(map(), String.t(), Agent.Address.t() | true) ::
          {:ok, map()} | {:error, :topology_receipt_capacity}
  def topology_acceptance(accepted, id, sender) do
    # A sender advances its durable outbox before sending a new ID. Any
    # delayed attempt for the previous ID has already passed its admission deadline.
    remaining = if sender == true, do: accepted, else: Map.reject(accepted, fn {_id, value} -> value == sender end)

    if map_size(remaining) < @topology_receipt_limit,
      do: {:ok, Map.put(remaining, id, sender)},
      else: {:error, :topology_receipt_capacity}
  end

  @spec acknowledge_topology_acceptance(map()) :: map()
  def acknowledge_topology_acceptance(%{active: %{topology_acceptance: nil}} = data), do: data

  def acknowledge_topology_acceptance(data) do
    {from, accepted} = data.active.topology_acceptance
    :gen_statem.reply(from, :accepted)

    data
    |> put_in([:topology_handoffs, :accepted], accepted)
    |> put_in([:active, :topology_acceptance], nil)
  end

  @spec commit_topology_options(map()) :: keyword()
  def commit_topology_options(data) do
    opts = [agent_revision: data.agent_revision + 1]

    case data.active.topology_sends do
      [] -> opts
      sends -> Keyword.put(opts, :topology_handoffs, append_topology_sends(data.topology_handoffs, sends))
    end
  end

  @spec append_topology_sends(map(), [map()]) :: map()
  def append_topology_sends(handoffs, sends), do: %{handoffs | outbox: handoffs.outbox ++ sends}

  @spec register_wakes(map()) :: :ok | {:error, term()}
  def register_wakes(%{jido: nil}), do: :ok

  def register_wakes(data) do
    Jido.Instance.Wake.register(
      data.jido,
      data.agent_address,
      data.active.turn_id,
      data.active.waits
    )
  end

  @spec durable_wake?(term()) :: boolean()
  def durable_wake?(%Jido.Signal{type: "jido.durable.wake", data: data}) do
    is_map(data) and is_binary(data[:turn_id]) and is_binary(data[:wait_id]) and
      is_integer(data[:deadline])
  end

  def durable_wake?(_signal), do: false

  defp admit_turn(agent, signal, context, data) do
    with {:ok, inputs} <- Jido.Agent.Plugin.prepare(agent, signal, data.plugin_specs),
         {:ok, command} <- Command.new_trusted_agent(agent, signal, context) do
      Plugin.admit(%{command | plugin_inputs: inputs}, data)
    end
  end

  defp advance_owned_execution(runner, id, worker) do
    Lifecycle.advance_execution(runner, id)
  catch
    :exit, {:noproc, {GenServer, :call, [^worker | _]}} ->
      {:error, :not_found}

    :exit, {{%CanonicalError{reason: {:limit, _, _}}, _stack}, {GenServer, :call, [^worker | _]}} ->
      {:error, :not_found}
  end

  defp execution_input(%Jido.Instruction{kind: :flow} = instruction, kind) do
    # The Flow input node also validates. Give a Handoff the original bound value at both checks.
    with {:ok, params} <-
           Jido.Exec.Validation.input(instruction.target, instruction.params, %{
             phase: :flow_input
           }),
         do: {:ok, if(kind == :restore_handoff, do: instruction.params, else: params)}
  end

  defp execution_order(runnable) do
    index =
      case Jido.Exec.Fact.value(runnable.input_fact) do
        {:jido_map_item, index, _id, _params} -> index
        _value -> 0
      end

    {elem(Runic.Workflow.Runnable.order_key(runnable), 0), Map.get(runnable.node, :name), index,
     Runic.Workflow.Runnable.activation_id(runnable)}
  end

  defp settle_worker(runner, active, config, context) do
    result =
      if active.durable do
        with {:ok, workflow} <- Runner.get_workflow(runner, active.worker_id),
             do: Jido.Exec.Result.project(workflow)
      else
        with {:ok, observation} <- Runner.execution(runner, active.worker_id, active.execution_id),
             {:ok, workflow} <- Runner.get_workflow(runner, active.worker_id),
             do: Jido.Exec.result(workflow, observation)
      end

    case AgentRunner.finish_for_server(active.prepared, result) do
      {:error, _stage, reason} ->
        {:error, if(match?({:error, _}, result), do: :running, else: :settling), reason}

      result when elem(result, 0) in [:ok, :handoff] ->
        {candidate, directives} = Projection.success_candidate_and_directives(result)
        context = %{context | agent: candidate, state_version: context.state_version + 1}

        with :ok <- immutable_definition(config.agent, candidate),
             :ok <- Effects.validate_batch(directives, %{config | agent: candidate}),
             {:ok, effects, sends} <- Effects.prepare_topology_handoffs(directives, context) do
          {:ok, put_elem(result, tuple_size(result) - 1, effects), sends}
        else
          {:error, reason} -> {:error, :directives, reason}
        end
    end
  end

  defp immutable_definition(source, candidate) do
    if Agent.definition(source) == Agent.definition(candidate),
      do: :ok,
      else: {:error, :agent_definition_changed}
  end
end
