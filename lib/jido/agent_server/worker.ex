defmodule Jido.AgentServer.Worker do
  @moduledoc false

  @behaviour :gen_statem

  @typedoc "A local AgentServer PID or registered OTP server name."
  @type server :: :gen_statem.server_ref()

  @type signal_result :: {:ok, Jido.AgentServer.TurnResult.t()} | {:error, term()}

  alias Jido.AgentOwnership
  alias Jido.AgentServer.{Lifecycle, Pending, Plugin, Snapshot, Status, Topology}
  alias Jido.AgentServer.Supervisor, as: ServerSupervisor
  alias Jido.AgentServer.Worker.{Client, Control, Execution, Options, Ownership, Projection, Turns}
  alias Jido.Signal
  alias Runic.Identity.CanonicalError

  @type pending :: Pending.t()

  @doc "Returns a child specification for OTP supervision."
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    agent = Keyword.fetch!(opts, :agent)

    %{
      id: {__MODULE__, opts[:jido], opts[:partition], agent.id},
      start: ServerSupervisor.start_spec(opts),
      restart: :transient,
      type: :supervisor,
      shutdown: :infinity
    }
  end

  @doc "Starts a registered AgentServer under the selected Jido instance supervisor."
  @spec start(keyword()) :: Supervisor.on_start_child()
  def start(opts) when is_list(opts) do
    if Keyword.keyword?(opts) and not is_nil(opts[:jido]) do
      with {:ok, opts} <- Options.activation_options(opts) do
        start_activation(opts)
      end
    else
      Lifecycle.invalid_options("start requires a Jido instance")
    end
  catch
    :exit, _ -> Lifecycle.invalid_options("Jido instance is not available")
  end

  def start(_), do: Lifecycle.invalid_options("options must be a keyword list")

  defp start_activation(opts) do
    case ServerSupervisor.start_activation(
           Jido.Instance.Names.agent_supervisor(opts[:jido]),
           child_spec(opts)
         ) do
      {:error, {:shutdown, {:failed_to_start_child, __MODULE__, {:already_started, pid}}}} ->
        {:error, {:already_started, pid}}

      result ->
        result
    end
  end

  @doc "Looks up an AgentServer in one instance and partition. Returns nil when absent."
  @spec whereis(atom(), String.t(), keyword()) :: pid() | nil
  defdelegate whereis(jido, id, opts \\ []), to: Client

  @doc "Returns true for a live local AgentServer PID or OTP name."
  @spec alive?(server()) :: boolean()
  defdelegate alive?(server), to: Client

  @doc """
  Starts a bare worker with one validated Agent instance and a running `runner:`.
  Runtime Plugins require an activation. Prefer `child_spec/1` or `start/1`.
  Bare-worker standalone use requires the nested Store module. `jido:` selects the live
  instance's Runner, Store, and registration. Turns are local and temporary.
  `max_postponed_signals:` defaults to 1,000; use a non-negative integer or
  `:infinity`. This bounds postponed turns, not the process mailbox.
  `turn_timeout:` defaults to 60,000 ms; use any non-negative integer in
  milliseconds or `:infinity`. Long Turn deadlines use bounded timer intervals.
  """
  @spec start_link(keyword()) :: :gen_statem.start_ret()
  def start_link(opts) when is_list(opts) do
    with {:ok, opts} <- Options.activation_options(opts),
         :ok <- Options.require_unclustered_worker(opts[:jido]),
         {:ok, specs} <-
           Jido.Plugin.Normalizer.normalize_runtime(
             Jido.Agent.Plugin.declarations(opts[:agent]),
             opts[:plugin_runtime_options]
           ) do
      if not Jido.Agent.Topology.empty?(opts[:agent].topology) or
           Topology.buses(opts[:agent]) != [] or
           opts[:persistence] not in [nil, false] or
           Enum.any?(specs, &match?(%{agent_server: %{runtime?: true}}, &1)) do
        Lifecycle.invalid_options("runtime Plugins require a supervisor; use child_spec/1 or start/1")
      else
        start_worker(opts, nil)
      end
    end
  end

  def start_link(_opts), do: Lifecycle.invalid_options("options must be a keyword list")

  @doc false
  defdelegate activation_options(opts), to: Options

  @doc false
  def start_worker(opts, activation) do
    initial = {Keyword.fetch!(opts, :agent), Keyword.put(opts, :activation, activation)}

    case Keyword.get(opts, :name) do
      nil -> :gen_statem.start_link(__MODULE__, initial, [])
      name when is_atom(name) -> :gen_statem.start_link({:local, name}, __MODULE__, initial, [])
      name -> :gen_statem.start_link(name, __MODULE__, initial, [])
    end
  end

  @doc false
  defdelegate validate_defaults(opts), to: Options

  @doc false
  @spec stop(server(), term(), timeout()) :: {:ok, Snapshot.t()} | {:error, term()}
  defdelegate stop(server, reason \\ :shutdown, timeout \\ 5_000), to: Client

  @doc """
  Cancels only the active turn with this ID. A different active ID returns
  `{:error, :stale_turn}`. An idle server returns `{:error, :not_running}`.
  Successful cancellation confirms cleanup, as with `cancel/2`.
  """
  @spec cancel_turn(server(), String.t(), timeout()) :: :ok | {:error, term()}
  defdelegate cancel_turn(server, turn_id, timeout \\ 5_000), to: Client

  @doc """
  Closes admission and rejects queued turns with `:quiesced`. Waits for the
  active turn and post-commit work. Set `active: :cancel` to cancel pre-commit
  work; accepted saves and effects must finish. Reads remain available.
  `timeout:` is a finite control budget (default 5,000 ms). On expiry admission
  stays closed. Caller wait allows a further 1,000 ms for the control reply;
  an unresponsive server causes an OTP timeout exit. Call `resume/2` after the
  server settles. Owned callbacks cannot
  call this synchronous control.
  """
  @spec quiesce(server(), keyword()) :: {:ok, Status.t()} | {:error, term()}
  defdelegate quiesce(server, opts \\ []), to: Client

  @doc "Opens admission after quiescence. An uncertain hibernation save forbids resume."
  @spec resume(server(), timeout()) :: {:ok, Status.t()} | {:error, term()}
  defdelegate resume(server, timeout \\ 5_000), to: Client

  @doc "Returns one committed Plugin-owned state field."
  @spec plugin_state(server(), module(), timeout()) :: {:ok, term()} | {:error, term()}
  defdelegate plugin_state(server, plugin, timeout \\ 5_000), to: Client

  @doc """
  Runs one Signal. Accepts a timeout or `timeout:`, `admission_timeout:`, and
  `context:` options. Admission timeout defaults to 5,000 ms; use `:infinity`
  to let queued work wait without a deadline. It is separate from caller wait.
  Finite admission deadlines require a caller on the server's node.
  Caller timeout exits the caller, as with OTP calls; it does not cancel work.
  Finite waits must be in `0..4_294_967_295` ms. Context accepts a
  map, keyword list, or nil. It is not stored in Agent state or Signal data.
  Context keys `:turn_id` and the Agent command keys are reserved.
  A durable caller can select a known `:turn_id` option and retain the result
  with `result_handoff: true`, as with `submit/3`.
  """
  @spec call(server(), Signal.t(), timeout() | keyword()) :: signal_result()
  defdelegate call(server, signal, timeout_or_opts \\ 5_000), to: Client

  @doc false
  defdelegate call_options(timeout_or_opts), to: Options

  @doc """
  Submits one turn with optional `context:`, `admission_timeout:`, `turn_id:`,
  and `result_handoff:` and returns a pending result handle. Admission timeout
  defaults to 5,000 ms. It limits the wait before execution, not execution
  itself or a later `await` call. Finite admission deadlines require a caller
  on the server's node. A supplied `turn_id:` must be a nonempty string and
  lets durable product data name the Turn before submission. Set
  `result_handoff: true` only for a durable Agent. The Agent retains that exact
  terminal result and rejects later Turns until
  `Jido.acknowledge_turn_result/3` clears it.

  Each submission uses its own admission slot, including submissions that reuse
  a Turn ID. Cancellation by ID addresses only the active Turn. Durable result
  lookup addresses the retained terminal result until acknowledgment.

  Submission does not confirm that execution has started. Use `await/2` from
  this same process to collect the result. The handle hides the OTP request.
  Invalid options return an error before submission.
  """
  @spec submit(server(), Signal.t(), keyword()) :: pending() | {:error, term()}
  defdelegate submit(server, signal, opts \\ []), to: Client

  @doc """
  Sends one Signal without a reply, with optional `context:`.
  Delivery is best effort. A failed turn logs its ID and preserves state.
  Excess casts are dropped and logged when the postponed turn limit is reached.
  Casts have no admission deadline. Invalid options fail before sending.
  """
  @spec cast(server(), Signal.t(), keyword()) :: :ok | {:error, term()}
  defdelegate cast(server, signal, opts \\ []), to: Client

  @doc """
  Waits for a submitted turn and returns the same turn result as `call/3`.

  A timeout returns `{:error, :timeout}` without cancelling the turn or losing
  its reply. Call `await` again from the submitting process to keep waiting.
  A result can be collected only once. This handle is not durable and cannot
  be transferred to another process. Use `abandon/1` when its reply is no longer
  needed. Do not await a handle after collection or abandonment.
  """
  @spec await(pending(), timeout()) :: signal_result()
  defdelegate await(pending, timeout \\ 5_000), to: Client

  @doc """
  Discards a pending reply and releases its OTP request monitor. This does not
  cancel the submitted turn. Only the submitting process can abandon a handle.
  Discards an already queued reply too. Do not await this handle again.
  """
  @spec abandon(pending()) :: :ok | {:error, term()}
  defdelegate abandon(pending), to: Client

  @doc "Returns phase, identity, revision, queue counts, and a bounded active turn view."
  @spec status(server(), timeout()) :: Status.t() | {:error, term()}
  defdelegate status(server, timeout \\ 5_000), to: Client

  @doc "Returns one committed Agent and revision from the same server event."
  @spec snapshot(server(), timeout()) :: Snapshot.t() | {:error, term()}
  defdelegate snapshot(server, timeout \\ 5_000), to: Client

  @doc false
  @spec ownership(server(), timeout()) :: {:ok, AgentOwnership.t() | nil} | {:error, term()}
  defdelegate ownership(server, timeout), to: Client

  @doc false
  @spec ownership_context(server(), timeout()) :: {:ok, map()} | {:error, term()}
  defdelegate ownership_context(server, timeout), to: Client

  @doc false
  @spec transfer_ownership(server(), map(), AgentOwnership.t() | nil, String.t(), timeout()) ::
          {:ok, AgentOwnership.t()} | {:error, term()}
  defdelegate transfer_ownership(server, owner, expected, request_id, timeout), to: Client

  @doc """
  Waits for Plugin startup and readiness. Caller timeout does not stop startup.

  Returns `{:error, reason}` when the worker failed to start, for example
  `:not_found`, `:conflict`, or `:deleted`, and `{:error, :timeout}` when the
  wait ends first. `{:error, :noproc}` means the process is gone and no start
  failure is recorded for it.
  """
  @spec await_ready(server(), timeout()) :: :ok | {:error, term()}
  defdelegate await_ready(server, timeout \\ 5_000), to: Client

  @impl true
  def callback_mode, do: :handle_event_function

  @impl true
  def init({agent, opts}), do: Control.init_worker(agent, opts)

  @impl true
  def handle_event({:call, from}, :child_context, phase, data),
    do: {:keep_state_and_data, Projection.reply(from, Ownership.child_context(phase, data))}

  def handle_event({:call, from}, {:reserve_child, tag, token}, _phase, data),
    do: Ownership.reserve_child(from, tag, token, data)

  def handle_event({:call, from}, {:forget_child, tag, root}, _phase, data),
    do: Ownership.forget_child(from, tag, root, data)

  def handle_event({:call, from}, :stop_target, _phase, data) do
    result =
      if Control.control_caller?(from, data),
        do: {:error, :reentrant_turn},
        else: {:ok, self(), data.activation || self()}

    {:keep_state_and_data, Projection.reply(from, result)}
  end

  def handle_event({:call, from}, {:control, kind, policy, timeout}, phase, data),
    do: Control.handle_control_request(from, kind, policy, timeout, phase, data)

  def handle_event({:call, from}, :resume, phase, data),
    do: Control.handle_resume(from, phase, data)

  def handle_event(:internal, :control_progress, _phase, data),
    do: Control.control_progress(data)

  def handle_event(:info, {:control_timeout, token}, _phase, %{control: %{token: token}} = data),
    do: Control.control_timeout(data)

  def handle_event(:info, {ref, result}, _phase, %{control: %{task: %{ref: ref}}} = data),
    do: Control.handle_control_task_result(result, data)

  def handle_event(
        :info,
        {:DOWN, ref, :process, _, _},
        _phase,
        %{control: %{task: %{ref: ref}}} = data
      ),
      do: Control.control_failed(data, :indeterminate, false)

  def handle_event(:info, {:idle_timeout, token}, :idle, %{idle_timer: {_, token}} = data),
    do: Control.handle_idle_timeout(:idle, data)

  def handle_event(
        :info,
        {:idle_timeout, token},
        :waiting,
        %{idle_timer: {_, token}, active: %{worker: nil, operation: nil, waits: [_ | _]}} = data
      ),
      do: Control.handle_idle_timeout(:waiting, data)

  # A recovery group can restart a Plugin while the worker still loads its
  # durable checkpoint. Do not give that Plugin the supplied initial state.
  def handle_event(
        {:call, _from},
        {kind, _package},
        :restoring,
        %{bootstrap: %{kind: :persistence}}
      )
      when kind in [:plugin_init, :plugin_start],
      do: {:keep_state_and_data, [:postpone]}

  def handle_event({:call, from}, {kind, package}, _phase, data)
      when kind in [:plugin_init, :plugin_start] do
    spec = Enum.find(data.plugin_specs, &(&1.module == package))

    result =
      cond do
        is_nil(spec) -> {:error, :plugin_not_found}
        kind == :plugin_init -> {:ok, Plugin.init(data, spec, self())}
        true -> {:ok, Plugin.init(data, spec, self()), spec}
      end

    {:keep_state_and_data, Projection.reply(from, result)}
  end

  def handle_event({:call, from}, :snapshot, phase, _data)
      when phase in [:initializing, :restoring],
      do: {:keep_state_and_data, Projection.reply(from, {:error, :not_ready})}

  def handle_event({:call, from}, :snapshot, _phase, data),
    do: {:keep_state_and_data, Projection.reply(from, Snapshot.new(data))}

  def handle_event(:cast, {kind, _source, _signal}, phase, _data)
      when kind in [:topology_output, :topology_bus] and
             phase in [:initializing, :restoring],
      do: {:keep_state_and_data, [:postpone]}

  def handle_event(:cast, {:topology_output, tag, signal}, _phase, data) do
    case Topology.member_output(Map.put(data, :server, self()), tag, signal) do
      :ok -> :keep_state_and_data
      {:error, reason} -> {:keep_state, Control.topology_delivery_failed(data, signal, reason)}
    end
  end

  def handle_event(:cast, {:topology_bus, name, signal}, _phase, data) do
    case Topology.output(Map.put(data, :server, self()), %{kind: :bus, name: name}, signal) do
      :ok -> :keep_state_and_data
      {:error, reason} -> {:keep_state, Control.topology_delivery_failed(data, signal, reason)}
    end
  end

  def handle_event({:call, from}, :await_ready, phase, data)
      when phase in [:restoring, :initializing] do
    {caller, _} = from

    if Lifecycle.owned_process?(caller, data.bootstrap.task.pid, [], 0) do
      {:keep_state_and_data, Projection.reply(from, {:error, :reentrant_turn})}
    else
      {:keep_state, %{data | ready_waiters: [from | data.ready_waiters]}}
    end
  end

  def handle_event({:call, from}, :await_ready, :faulted, _data),
    do: {:keep_state_and_data, Projection.reply(from, {:error, :reconciliation_required})}

  def handle_event({:call, from}, :await_ready, _phase, _data),
    do: {:keep_state_and_data, Projection.reply(from, :ok)}

  def handle_event({:call, from}, {:plugin_state, package}, _phase, data) do
    result =
      case Enum.find(data.plugin_specs, &(&1.module == package)) do
        nil -> {:error, :plugin_not_found}
        spec -> {:ok, Plugin.owned_state(data.agent, spec)}
      end

    {:keep_state_and_data, Projection.reply(from, result)}
  end

  def handle_event(
        type,
        {:turn, token, signal, context, deadline, reply_gate},
        phase,
        data
      ),
      do:
        handle_event(
          type,
          {:turn, token, signal, context, deadline, reply_gate, false},
          phase,
          data
        )

  def handle_event(
        type,
        {:turn, _token, _signal, _context, _deadline, reply_gate, _result_handoff},
        phase,
        data
      )
      when phase in [:restoring, :initializing],
      do: Turns.reject_turn(type, :not_ready, data, reply_gate)

  def handle_event(
        type,
        {:turn, token, _signal, _context, _deadline, reply_gate, _result_handoff},
        :faulted,
        data
      ),
      do: Turns.reject_postponed_turn(type, token, :reconciliation_required, data, reply_gate)

  def handle_event({:call, from}, {:cancel, _id}, phase, _data)
      when phase in [:restoring, :initializing],
      do: {:keep_state_and_data, Projection.reply(from, {:error, :not_running})}

  def handle_event(:info, {ref, result}, phase, %{bootstrap: %{task: %{ref: ref}}} = data)
      when phase in [:restoring, :initializing],
      do: Control.handle_bootstrap_result(result, data)

  def handle_event(
        :info,
        {:readiness_timeout, token},
        phase,
        %{bootstrap: %{token: token}} = data
      )
      when phase in [:restoring, :initializing],
      do: {:stop, {:shutdown, Control.bootstrap_timeout(data)}, data}

  def handle_event(
        :info,
        {:DOWN, ref, :process, _pid, _reason},
        phase,
        %{bootstrap: %{task: %{ref: ref}}} = data
      )
      when phase in [:restoring, :initializing],
      do: {:stop, {:shutdown, :plugin_start_failed}, data}

  def handle_event({:call, from}, :status, phase, data),
    do: {:keep_state_and_data, [{:reply, from, Projection.public_status(phase, data)}]}

  def handle_event({:call, from}, :ownership, _phase, data),
    do: {:keep_state_and_data, Projection.reply(from, Ownership.ownership_status(data))}

  def handle_event({:call, from}, :ownership_context, _phase, data),
    do: {:keep_state_and_data, Projection.reply(from, {:ok, Ownership.ownership_context(data)})}

  def handle_event(
        {:call, from},
        {:transfer_ownership, owner, expected, request_id},
        _phase,
        data
      ),
      do: Ownership.transfer_ownership(from, owner, expected, request_id, data)

  def handle_event(
        {:call, from},
        {:cancel, id},
        :handoff_pending,
        %{pending_handoff: %{receipt: receipt} = pending} = data
      ) do
    if id != :active and id != receipt.id and id != pending.active.turn_id do
      {:keep_state_and_data, Projection.reply(from, {:error, :stale_turn})}
    else
      Turns.cancel_pending_handoff(data, pending, from)
    end
  end

  def handle_event({:call, from}, {:cancel, _id}, :idle, _data),
    do: {:keep_state_and_data, Projection.reply(from, {:error, :not_running})}

  def handle_event({:call, from}, {:cancel, _id}, :faulted, _data),
    do: {:keep_state_and_data, Projection.reply(from, {:error, :reconciliation_required})}

  def handle_event({:call, from}, {:cancel, _id}, :waiting, %{admission_mode: :blocked}),
    do: {:keep_state_and_data, Projection.reply(from, {:error, :unsafe_resume})}

  def handle_event(
        {:call, from} = type,
        {:cancel, id},
        :saving,
        %{active: %{operation: %{kind: :durable_release}}} = data
      ) do
    cond do
      id != :active and id != data.active.turn_id and id != data.active.handoff_receipt.id ->
        {:keep_state_and_data, Projection.reply(from, {:error, :stale_turn})}

      Lifecycle.reentrant?(type, data) ->
        {:keep_state_and_data, Projection.reply(from, {:error, :reentrant_turn})}

      true ->
        {:keep_state, update_in(data.active.cancel_waiters, &[from | &1])}
    end
  end

  def handle_event({:call, from}, {:cancel, _id}, phase, _data)
      when phase in [:saving, :hibernating],
      do: {:keep_state_and_data, Projection.reply(from, {:error, :commit_in_progress})}

  def handle_event(
        {:call, from} = type,
        {:cancel, id},
        :effects,
        %{active: %{result: {:handoff, _, _, _}}} = data
      ) do
    cond do
      id != :active and id != data.active.turn_id and id != data.active.handoff_receipt.id ->
        {:keep_state_and_data, Projection.reply(from, {:error, :stale_turn})}

      Lifecycle.reentrant?(type, data) ->
        {:keep_state_and_data, Projection.reply(from, {:error, :reentrant_turn})}

      true ->
        data = update_in(data.active.cancel_waiters, &[from | &1])
        Turns.abort_turn(:effects, data, :cancelled)
    end
  end

  def handle_event({:call, from}, {:cancel, _id}, :effects, _data),
    do: {:keep_state_and_data, Projection.reply(from, {:error, :not_running})}

  def handle_event(:info, {:turn_timeout, _id}, phase, _data)
      when phase in [:saving, :hibernating, :effects],
      do: :keep_state_and_data

  def handle_event(:info, {:turn_timeout, _id}, :waiting, %{admission_mode: :blocked}),
    do: :keep_state_and_data

  def handle_event(
        :info,
        {:before_commit_timeout, id},
        :saving,
        %{active: %{turn_id: id, operation: %{kind: :before_commit}, storage: {_timer, deadline}}} = data
      ) do
    if System.monotonic_time(:millisecond) >= deadline,
      do: Turns.before_commit_timed_out(data),
      else: :keep_state_and_data
  end

  def handle_event(:info, {:persistence_timeout, id}, :saving, %{active: %{turn_id: id}} = data),
    do: Turns.stop_durable(data, :indeterminate)

  def handle_event(:internal, :effect_next, :effects, data),
    do: Turns.next_effect(data)

  def handle_event(
        :info,
        {:commit_timeout, id},
        :effects,
        %{active: %{turn_id: id, commit_hooks: [_ | _]}} = data
      ),
      do: Turns.effect_timed_out(data)

  def handle_event(
        :info,
        {:effect_timeout, id},
        :effects,
        %{active: %{turn_id: id, commit_hooks: []}} = data
      ),
      do: Turns.effect_timed_out(data)

  def handle_event({:call, from}, {:cancel, _id}, _phase, %{active: nil}),
    do: {:keep_state_and_data, Projection.reply(from, {:error, :not_running})}

  def handle_event({:call, from} = type, {:cancel, id}, phase, data) do
    cond do
      id != :active and id != data.active.turn_id and id != Projection.handoff_turn_id(data.active) and
          id != Projection.handoff_predecessor_id(data.active) ->
        {:keep_state_and_data, Projection.reply(from, {:error, :stale_turn})}

      Lifecycle.reentrant?(type, data) ->
        {:keep_state_and_data, Projection.reply(from, {:error, :reentrant_turn})}

      true ->
        data = update_in(data.active.cancel_waiters, &[from | &1])
        Turns.abort_turn(phase, data, :cancelled)
    end
  end

  def handle_event(:info, {:turn_timeout, id}, phase, %{active: %{turn_id: id}} = data),
    do: Turns.turn_timeout(id, phase, data)

  def handle_event({:call, _from} = type, {:accept_topology_handoff, id, address, signal, deadline}, phase, data),
    do: handle_event(type, {:accept_topology_handoff, id, address, signal, deadline, true}, phase, data)

  def handle_event(
        {:call, from},
        {:accept_topology_handoff, id, address, signal, deadline, sender},
        phase,
        data
      ),
      do: Turns.accept_topology_handoff(from, id, address, signal, deadline, sender, phase, data)

  def handle_event(
        type,
        {:turn, token, _signal, _context, _deadline, reply_gate, _result_handoff},
        _phase,
        data
      )
      when data.admission_mode != :open do
    {:keep_state, data, replies} = Turns.reject_postponed_turn(type, token, :quiesced, data, reply_gate)
    {:keep_state, data, replies ++ [{:next_event, :internal, :control_progress}]}
  end

  def handle_event(:cast, {:turn, _, _, _, _, _, _} = event, phase, data),
    do: Turns.handle_turn(:cast, event, phase, data)

  def handle_event({:call, _from} = type, {:turn, _, _, _, _, _, _} = event, phase, data),
    do: Turns.handle_turn(type, event, phase, data)

  def handle_event(
        :info,
        {ref, result},
        phase,
        %{active: %{operation: %{task: %{ref: ref}}}} = data
      ),
      do: Turns.handle_operation_reply(phase, result, data)

  def handle_event(:info, {:worker_complete, id}, :starting, %{active: %{worker_id: id}}),
    do: {:keep_state_and_data, [:postpone]}

  def handle_event(:info, {:worker_complete, id}, :running, %{active: %{worker_id: id}} = data),
    do: Execution.settle_running_worker(data)

  def handle_event(:info, {:DOWN, ref, :process, _pid, _reason}, phase, data)
      when is_map_key(data.instance_monitors, ref),
      do: Turns.stop_failed(data, Projection.execution_error("Instance ownership stopped", :instance_lost), phase)

  def handle_event(
        :info,
        {:DOWN, ref, :process, _pid, reason},
        phase,
        %{runner_ref: ref} = data
      ),
      do: Turns.stop_failed(data, Projection.execution_error("Runic Runner stopped", reason), phase)

  def handle_event(
        :info,
        {:DOWN, ref, :process, _pid, reason},
        phase,
        %{active: %{operation: %{task: %{ref: ref}}}} = data
      ),
      do: Turns.stop_failed(data, Projection.execution_error("Turn lifecycle task stopped", reason), phase)

  # Cleanup cancels the Worker. Its DOWN can arrive before the task result.
  def handle_event(:info, {:DOWN, ref, :process, _pid, _reason}, :cleaning, %{
        active: %{worker_ref: ref}
      }),
      do: :keep_state_and_data

  def handle_event(
        :info,
        {:DOWN, ref, :process, _pid, {%CanonicalError{reason: {:limit, _, _}} = error, _stack}},
        phase,
        %{active: %{worker_ref: ref, durable: true, persisted: true} = active} = data
      ) do
    data = %{data | active: %{active | worker: nil, worker_ref: nil}}

    if active.durable_next, do: {:keep_state, data}, else: Turns.abort_turn(phase, data, error)
  end

  def handle_event(
        :info,
        {:DOWN, ref, :process, _pid, reason},
        _phase,
        %{active: %{worker_ref: ref, durable: true}} = data
      ),
      do: {:stop, {:durable_worker_lost, reason}, data}

  def handle_event(
        :info,
        {:DOWN, ref, :process, _pid, reason},
        phase,
        %{active: %{worker_ref: ref}} = data
      ),
      do: Turns.stop_failed(data, Projection.execution_error("Owned Runic Worker stopped", reason), phase)

  def handle_event(
        :info,
        {:DOWN, ref, :process, _pid, reason},
        _phase,
        %{parent: %{monitor: ref}} = data
      ),
      do: Ownership.handle_parent_down(reason, data)

  def handle_event(:info, {ref, result}, _phase, %{parent_effect: %{task: %{ref: ref}}} = data),
    do: Ownership.handle_parent_effect_result(result, data)

  def handle_event(
        :info,
        {:orphan_timeout, ref},
        _phase,
        %{parent_effect: %{task: %{ref: ref}}} = data
      ),
      do: {:stop, {:shutdown, :orphan_dispatch_timeout}, data}

  def handle_event(
        :info,
        {:DOWN, ref, :process, _, _},
        _phase,
        %{parent_effect: %{task: %{ref: ref}}} = data
      ),
      do: {:stop, {:shutdown, :orphan_dispatch_failed}, data}

  def handle_event(:info, {:child_registered, tag, token, root}, _phase, data),
    do: Ownership.handle_child_registered(tag, token, root, data)

  def handle_event(:info, {:child_released, tag, token}, _phase, data),
    do: Ownership.handle_child_released(tag, token, data)

  def handle_event(:info, {:DOWN, ref, :process, pid, reason}, _phase, data)
      when is_map_key(data.child_monitors, ref),
      do: Ownership.handle_child_down(ref, pid, reason, data)

  def handle_event(
        :internal,
        :recover_turn,
        :idle,
        %{server_turn: %{status: :running} = receipt} = data
      ),
      do: Turns.start_turn(:cast, receipt.signal, receipt.context, data, {:restore, receipt})

  def handle_event(
        :internal,
        :recover_turn,
        :idle,
        %{server_turn: %{status: :released} = receipt} = data
      ),
      do: Turns.start_turn(:cast, receipt.signal, receipt.context, data, {:handoff, receipt})

  def handle_event(:internal, :recover_turn, _phase, _data), do: :keep_state_and_data

  def handle_event(:info, {:durable_advance, id}, :starting, %{active: %{turn_id: id}}),
    do: {:keep_state_and_data, [:postpone]}

  def handle_event(:info, {:durable_advance, id}, :running, %{active: %{turn_id: id}} = data),
    do: Execution.durable_advance(data)

  def handle_event(:internal, :durable_advance, :running, data),
    do: Execution.durable_advance(data)

  def handle_event(
        :info,
        {:durable_storage_timeout, ref},
        _phase,
        %{active: %{operation: %{task: %{ref: ref}, storage_timeout: {_timer, _deadline}}}} = data
      ),
      do: Turns.stop_durable(data, :indeterminate)

  def handle_event(
        :info,
        {:handoff_successor, id},
        :handoff_pending,
        %{pending_handoff: %{receipt: %{id: id, status: :released} = receipt} = pending} = data
      ) do
    type = if pending.from, do: {:call, pending.from}, else: :cast

    Turns.start_turn(
      type,
      receipt.signal,
      receipt.context,
      %{data | pending_handoff: nil},
      {:handoff, receipt},
      pending.requester
    )
  end

  def handle_event({:timeout, :topology_delivery}, state, _phase, data)
      when state in [:ready, :acknowledged] do
    {:keep_state, %{data | topology_delivery: state}, [{:next_event, :internal, :topology_delivery}]}
  end

  def handle_event(
        :internal,
        :topology_delivery,
        :idle,
        %{admission_mode: :open, topology_delivery: :ready, topology_handoffs: %{outbox: [_ | _]}} = data
      ),
      do: Control.start_topology_delivery(data)

  def handle_event(
        :internal,
        :topology_delivery,
        :idle,
        %{admission_mode: :open, topology_delivery: :acknowledged} = data
      ),
      do: Control.start_topology_checkpoint(data)

  def handle_event(:internal, :topology_delivery, _phase, _data), do: :keep_state_and_data

  def handle_event(:info, {ref, result}, phase, %{topology_delivery: {:sending, %{ref: ref} = task}} = data),
    do: Control.handle_topology_delivery_result(phase, result, task, data)

  def handle_event(:info, {:DOWN, ref, :process, _, _}, _phase, %{topology_delivery: {:sending, %{ref: ref}}} = data),
    do: Control.retry_topology_delivery(data, :topology_receiver_unavailable)

  def handle_event(
        :info,
        {ref, result},
        :saving,
        %{topology_delivery: {:checkpoint, %{ref: ref} = task, deadline, handoffs}} = data
      ),
      do: Control.handle_topology_checkpoint_result(result, task, deadline, handoffs, data)

  def handle_event(
        {:timeout, :topology_checkpoint},
        ref,
        :saving,
        %{topology_delivery: {:checkpoint, %{ref: ref} = task, _, _}} = data
      ) do
    Task.shutdown(task, :brutal_kill)
    Control.topology_checkpoint_failed(data, :indeterminate)
  end

  def handle_event(
        :info,
        {:DOWN, ref, :process, _, _},
        :saving,
        %{topology_delivery: {:checkpoint, %{ref: ref}, _, _}} = data
      ),
      do: Control.topology_checkpoint_failed(data, :indeterminate)

  def handle_event({:timeout, :topology_checkpoint}, _ref, _phase, _data), do: :keep_state_and_data

  def handle_event(:info, _message, _phase, _data), do: :keep_state_and_data

  # Without this clause a FunctionClauseError puts the data in the stacktrace.
  def handle_event(_type, _event, phase, _data), do: {:stop, {:unexpected_event, phase}}

  # OTP crash reports and :sys.get_status/1 read these terms. Agent state and
  # Signal data must not reach them.
  @impl true
  def format_status(status), do: Map.new(status, &Projection.redact_status/1)

  @impl true
  def terminate(_reason, phase, data), do: Control.terminate(phase, data)
end
