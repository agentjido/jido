defmodule Jido.AgentServer.Lifecycle do
  @moduledoc false

  @max_timeout 4_294_967_295
  @runtime_defaults [
    turn_timeout: 60_000,
    exec_opts: [],
    max_postponed_signals: 1_000,
    max_directives_per_turn: 1_000,
    directive_timeout: 5_000,
    default_dispatch: nil,
    readiness_timeout: 5_000,
    commit_timeout: 5_000,
    persistence: false,
    persistence_mode: :create,
    persistence_timeout: 5_000,
    idle_timeout: :infinity,
    idle_policy: :stop,
    plugin_runtime_options: []
  ]
  @runtime_keys Keyword.keys(@runtime_defaults)
  @startup_keys @runtime_keys ++ [:agent, :name, :runner, :jido, :partition]
  @exec_keys [
    :timeout,
    :max_attempts,
    :backoff,
    :base_delay_ms,
    :max_delay_ms,
    :max_concurrency,
    :hooks
  ]
  @hook_arities [
    on_dispatch: 2,
    on_complete: 3,
    on_failed: 3,
    on_idle: 1,
    on_persistence_error: 3,
    transform_runnables: 2
  ]
  @start_failures Module.concat(__MODULE__, StartFailures)
  @start_failure_slots 1_024

  require Logger

  alias Jido.Agent.Validation
  alias Jido.AgentServer.Supervisor, as: ServerSupervisor
  alias Jido.Durable.Continuation
  alias Jido.Durable.Runtime, as: DurableRuntime
  alias Jido.Persistence.ContinuationStore
  alias Jido.Trace.Context, as: TraceContext

  @spec max_timeout() :: pos_integer()
  def max_timeout, do: @max_timeout
  @spec runtime_defaults() :: keyword()
  def runtime_defaults, do: @runtime_defaults
  @spec runtime_keys() :: [atom()]
  def runtime_keys, do: @runtime_keys
  @spec startup_keys() :: [atom()]
  def startup_keys, do: @startup_keys

  @spec unique_keyword?(term()) :: boolean()
  def unique_keyword?(value) do
    is_list(value) and Keyword.keyword?(value) and
      Keyword.keys(value) == Enum.uniq(Keyword.keys(value))
  end

  @spec with_turn_timeout(keyword()) :: {:ok, keyword()} | {:error, Jido.Error.ValidationError.t()}
  def with_turn_timeout(opts) do
    if Keyword.has_key?(opts, :turn_timeout) do
      {:ok, opts}
    else
      config = Application.get_env(:jido, Jido.AgentServer, [])

      cond do
        not is_list(config) or not Keyword.keyword?(config) ->
          invalid_options("AgentServer application configuration must be a keyword list")

        not unique_keyword?(config) ->
          invalid_options("AgentServer application configuration keys must be unique")

        Keyword.keys(config) -- [:turn_timeout] != [] ->
          invalid_options("unknown AgentServer application configuration options")

        true ->
          {:ok,
           Keyword.put(
             opts,
             :turn_timeout,
             Keyword.get(config, :turn_timeout, @runtime_defaults[:turn_timeout])
           )}
      end
    end
  end

  @spec validate_runtime(keyword()) :: :ok | {:error, term()}
  def validate_runtime(opts) do
    with :ok <-
           validate_setting(
             opts[:turn_timeout] == :infinity or
               (is_integer(opts[:turn_timeout]) and opts[:turn_timeout] >= 0),
             :turn_timeout
           ),
         :ok <- validate_exec(opts[:exec_opts]),
         :ok <- validate_limit(opts, :max_postponed_signals),
         :ok <-
           Jido.Plugin.Normalizer.validate_runtime_options(opts[:plugin_runtime_options]),
         :ok <- validate_timeout(opts, :persistence_timeout),
         :ok <-
           validate_setting(
             opts[:persistence_mode] == :create or
               (opts[:persistence_mode] == :restore and persistence_enabled?(opts[:persistence])),
             :persistence_mode
           ),
         :ok <-
           validate_setting(
             opts[:idle_policy] != :hibernate or persistence_enabled?(opts[:persistence]),
             :idle_policy
           ),
         do: validate_namespace(opts)
  end

  # Instance defaults have no :jido here. They are checked when an Agent starts.
  defp validate_namespace(opts) do
    if persistence_enabled?(opts[:persistence]) and not is_nil(opts[:jido]) and
         is_nil(Jido.Instance.RuntimeStore.instance_namespace(opts[:jido])),
       do: invalid_options("persistence requires a Jido instance with a stable namespace"),
       else: :ok
  end

  @spec validate_timeout(keyword(), atom(), boolean()) :: :ok | {:error, Jido.Error.ValidationError.t()}
  def validate_timeout(opts, key, finite? \\ true) do
    value = Keyword.fetch!(opts, key)
    validate_setting((not finite? or value != :infinity) and validate_wait(value) == :ok, key)
  end

  @spec validate_limit(keyword(), atom()) :: :ok | {:error, Jido.Error.ValidationError.t()}
  def validate_limit(opts, key) do
    value = Keyword.fetch!(opts, key)
    validate_setting(value == :infinity or (is_integer(value) and value >= 0), key)
  end

  @spec validate_setting(boolean(), atom()) :: :ok | {:error, Jido.Error.ValidationError.t()}
  def validate_setting(true, _key), do: :ok
  def validate_setting(false, key), do: invalid_options("invalid #{key}")

  @spec validate_wait(term()) :: :ok | {:error, Jido.Error.ValidationError.t()}
  def validate_wait(:infinity), do: :ok
  def validate_wait(timeout) when is_integer(timeout) and timeout in 0..@max_timeout, do: :ok

  def validate_wait(_timeout),
    do: invalid_options("timeout must be in 0..#{@max_timeout} milliseconds or :infinity")

  @spec control_options(term()) ::
          {:ok, :finish | :cancel, timeout()} | {:error, Jido.Error.ValidationError.t()}
  def control_options(opts) do
    if unique_keyword?(opts) and Keyword.keys(opts) -- [:active, :timeout] == [] do
      active = Keyword.get(opts, :active, :finish)
      timeout = Keyword.get(opts, :timeout, 5_000)

      with :ok <- validate_setting(active in [:finish, :cancel], :active),
           :ok <- validate_timeout([timeout: timeout], :timeout),
           do: {:ok, active, timeout}
    else
      invalid_options("invalid control options")
    end
  end

  @spec control_wait(non_neg_integer()) :: non_neg_integer()
  def control_wait(timeout), do: min(@max_timeout, timeout + 1_000)

  @spec turn_context(term(), [atom()]) :: {:ok, map()} | {:error, term()}
  def turn_context(opts, allowed) do
    if unique_keyword?(opts) and Keyword.keys(opts) -- allowed == [] do
      validate_turn_context(opts)
    else
      invalid_options("invalid turn options")
    end
  end

  defp validate_turn_context(opts) do
    with {:ok, context} <- Validation.normalize_context(Keyword.get(opts, :context)),
         :ok <- Validation.validate_caller_context(context) do
      if Enum.any?([:turn_id, :trace_context], &Map.has_key?(context, &1)),
        do: invalid_options(":turn_id and :trace_context are reserved"),
        else: {:ok, context}
    end
  end

  @spec admission_deadline(keyword()) ::
          {:ok, :infinity | {node(), integer()}} | {:error, Jido.Error.ValidationError.t()}
  def admission_deadline(opts) do
    with {:ok, timeout} <- admission_timeout(opts) do
      deadline =
        if timeout == :infinity,
          do: :infinity,
          else: {node(), System.monotonic_time(:millisecond) + timeout}

      {:ok, deadline}
    end
  end

  @spec admission_timeout(keyword()) :: {:ok, timeout()} | {:error, Jido.Error.ValidationError.t()}
  def admission_timeout(opts) do
    timeout = Keyword.get(opts, :admission_timeout, 5_000)
    with :ok <- validate_wait(timeout), do: {:ok, timeout}
  end

  @spec admission_status(:infinity | {node(), integer()}) ::
          :ok | {:error, :admission_clock_unavailable | :admission_timeout}
  def admission_status(:infinity), do: :ok

  def admission_status({origin, _deadline}) when origin != node(),
    do: {:error, :admission_clock_unavailable}

  def admission_status({_origin, deadline}) do
    if System.monotonic_time(:millisecond) >= deadline,
      do: {:error, :admission_timeout},
      else: :ok
  end

  @spec queue_decision(map(), term(), non_neg_integer() | :infinity) ::
          :duplicate | {:overloaded, non_neg_integer()} | :accept
  def queue_decision(postponed, token, limit) do
    count = map_size(postponed)

    cond do
      Map.has_key?(postponed, token) -> :duplicate
      limit != :infinity and count >= limit -> {:overloaded, count}
      true -> :accept
    end
  end

  @spec execution_policy(keyword()) :: map()
  def execution_policy(opts), do: opts |> Keyword.delete(:hooks) |> DurableRuntime.execution_policy()

  @spec execution_hooks(keyword(), term()) :: keyword()
  def execution_hooks(hooks, trace) do
    hooks = Enum.map(hooks, fn {name, fun} -> {name, safe_hook(name, fun)} end)
    dispatch = Keyword.get(hooks, :on_dispatch)
    failed = Keyword.get(hooks, :on_failed)

    hooks
    |> Keyword.put(:on_dispatch, fn runnable, state ->
      Logger.metadata(if trace, do: Map.to_list(Jido.Trace.telemetry_context(trace)), else: [])
      TraceContext.put(trace)
      if dispatch, do: dispatch.(runnable, state)
    end)
    |> Keyword.put(:on_failed, fn runnable, error, state ->
      try do
        if failed, do: failed.(runnable, error, state)
      after
        Logger.put_process_level(self(), :error)
      end
    end)
  end

  @spec reentrant?(:gen_statem.event_type(), map()) :: boolean()
  def reentrant?(:cast, _data), do: false
  def reentrant?(_type, %{active: nil}), do: false

  def reentrant?({:call, {caller, _tag}}, data) do
    Enum.any?(
      [data.active.worker, operation_pid(data.active.operation)],
      fn root -> is_pid(root) and owned_process?(caller, root, [], 0) end
    )
  end

  @spec bootstrap_caller?(GenServer.from(), map()) :: boolean()
  def bootstrap_caller?(_from, %{bootstrap: nil}), do: false

  def bootstrap_caller?({caller, _}, data),
    do: owned_process?(caller, data.bootstrap.task.pid, [], 0)

  @spec owned_process?(pid(), pid(), [pid()], non_neg_integer()) :: boolean()
  def owned_process?(pid, root, _visited, _depth) when pid == root, do: true
  def owned_process?(pid, _root, _visited, _depth) when pid == self(), do: false

  def owned_process?(pid, _root, _visited, depth) when node(pid) != node() or depth >= 8,
    do: false

  def owned_process?(pid, root, visited, depth) do
    if pid in visited do
      false
    else
      callers =
        case Process.info(pid, :dictionary) do
          {:dictionary, dictionary} -> Keyword.get(dictionary, :"$callers", [])
          nil -> []
        end

      Enum.any?(
        Enum.filter(List.wrap(callers), &is_pid/1),
        &owned_process?(&1, root, [pid | visited], depth + 1)
      )
    end
  end

  @spec outcome_status(term()) :: :cancelled | :timed_out | :failed
  def outcome_status(:cancelled), do: :cancelled
  def outcome_status(:turn_timeout), do: :timed_out
  def outcome_status(_reason), do: :failed

  @spec outcome(map(), non_neg_integer(), atom(), atom(), boolean(), non_neg_integer()) :: map()
  def outcome(active, state_version, status, stage, committed, count) do
    outcome = %{
      turn_id: active.turn_id,
      signal_id: active.signal_id,
      status: status,
      stage: stage,
      committed?: committed,
      state_version_before: active.start_version,
      state_version_after: state_version,
      directive_count: count,
      duration_ms:
        max(
          System.convert_time_unit(
            System.monotonic_time() - active.span.at,
            :native,
            :millisecond
          ),
          0
        )
    }

    handoff_chain? =
      case active do
        %{chain_order: order} when order > 0 -> true
        _ -> match?({:handoff, _, %Jido.Instruction{}, _}, Map.get(active, :result))
      end

    if handoff_chain? do
      Map.merge(outcome, %{chain_id: active.chain_id, chain_order: active.chain_order})
    else
      outcome
    end
  end

  @spec start(map(), :create | :restore) ::
          {:ok, Jido.Agent.t(), non_neg_integer(), non_neg_integer(), Jido.Persistence.Config.t() | nil, map() | nil,
           map(), [String.t()]}
          | {:error, term()}
          | {:error, Jido.Agent.Runner.stage(), term()}
  def start(data, mode) do
    data |> open_activation(mode) |> remember_start_failure(data)
  end

  @doc false
  @spec init_start_failures() :: :ok
  def init_start_failures do
    :ets.new(@start_failures, [:named_table, :set, :public, read_concurrency: true])
    :ok
  end

  @doc false
  # A failed start can stop the worker and its root before the caller reaches
  # them. Keep the reason by pid in a fixed set of slots, so it stays readable
  # after both exit and the storage stays bounded. A later failure in the same
  # slot replaces it.
  @spec start_failure(pid()) :: {:ok, term()} | :error
  def start_failure(pid) when is_pid(pid) do
    case :ets.lookup(@start_failures, start_failure_slot(pid)) do
      [{_slot, ^pid, reason}] -> {:ok, reason}
      _other -> :error
    end
  rescue
    ArgumentError -> :error
  end

  @doc false
  @spec ready_exit(term(), term()) :: {:error, term()}
  def ready_exit(_server, {:timeout, _call}), do: {:error, :timeout}
  def ready_exit(_server, {{:shutdown, reason}, _call}), do: {:error, reason}

  def ready_exit(server, {:noproc, _call}) when is_pid(server) do
    case start_failure(server) do
      {:ok, reason} -> {:error, reason}
      :error -> {:error, :noproc}
    end
  end

  def ready_exit(_server, {reason, _call}), do: {:error, reason}
  def ready_exit(_server, reason), do: {:error, reason}

  @doc false
  @spec record_start_failure(term(), [term()]) :: :ok
  def record_start_failure(reason, pids) when is_list(pids) do
    for pid <- pids, is_pid(pid) do
      true = :ets.insert(@start_failures, {start_failure_slot(pid), pid, reason})
    end

    :ok
  rescue
    ArgumentError -> :ok
  end

  defp start_failure_slot(pid), do: :erlang.phash2(pid, @start_failure_slots)

  # Bootstrap runs in a Task, so the first caller is the worker.
  defp remember_start_failure({:error, reason} = error, data) do
    record_start_failure(reason, [data.activation | Enum.take(Process.get(:"$callers", []), 1)])
    error
  end

  defp remember_start_failure(result, _data), do: result

  defp open_activation(data, mode) do
    with :ok <- ServerSupervisor.close_execution(data.activation_state),
         {:ok, config} <- Jido.Persistence.resolve_agent_config(data.persistence, data.jido),
         {:ok, agent, revision, agent_revision, turn, handoffs, cleanup_ids} <-
           Jido.Persistence.open_agent(
             config,
             data.agent,
             mode,
             [reason: :activate, topology_owner: topology_owner(data)] ++ persistence_options(data)
           ),
         {:ok, agent} <- Validation.validate_instance(agent),
         {:ok, revision, turn} <- settle_unreleased_handoff(data, config, agent, revision, turn),
         :ok <- validate_continuation(agent, turn),
         :ok <- reconcile_owned_member(data) do
      {:ok, agent, revision, agent_revision, config, turn, handoffs, cleanup_ids}
    end
  end

  defp reconcile_owned_member(%{jido: instance, agent_address: address, parent: %{tag: "$topology/" <> _}})
       when is_atom(instance) and not is_nil(instance),
       do: Jido.Instance.RuntimeStore.delete(instance, :agent_reconciliation, address)

  defp reconcile_owned_member(_data), do: :ok

  defp topology_owner(%{parent: %{tag: "$topology/" <> _ = slot, agent_id: id}, agent_address: address}),
    do: %{address: %{address | id: id}, slot: slot}

  defp topology_owner(_data), do: nil

  @spec save(map(), Jido.Agent.t(), non_neg_integer(), non_neg_integer(), term(), keyword()) ::
          :ok | {:error, term()}
  def save(data, agent, revision, expected_revision, server_turn, opts \\ []) do
    persistence_opts =
      persistence_options(data) ++
        [
          agent_revision: Keyword.get(opts, :agent_revision, data.agent_revision),
          revision: revision,
          expected_revision: expected_revision,
          server_turn: server_turn,
          # Only hibernation saves without a new revision.
          reason: if(revision == expected_revision, do: :hibernate, else: :commit)
        ]

    handoffs = Keyword.get(opts, :topology_handoffs, :preserve)
    # Hibernation must reproduce the stored record. Retire collected IDs only on a new revision.
    collected = if revision == expected_revision, do: [], else: collected_execution_ids(data.activation_state)

    checkpoint = fn ->
      Jido.Persistence.save_agent_runtime(data.persistence, agent, persistence_opts, handoffs, collected)
    end

    with :ok <- Jido.Persistence.Store.commit_with(data.persistence.store, opts[:plugin_write], checkpoint),
         do: forget_collected_executions(data.activation_state, collected)
  end

  defp collected_execution_ids(state) do
    :ets.select(state, [{{{:execution_collected, :"$1"}, :_}, [], [:"$1"]}])
  end

  defp forget_collected_executions(state, ids) do
    Enum.each(ids, &:ets.delete(state, {:execution_collected, &1}))
  rescue
    ArgumentError -> :ok
  end

  @spec write_result(result, integer()) :: result | {:error, :indeterminate} when result: term()
  def write_result(result, deadline) do
    if System.monotonic_time(:millisecond) >= deadline,
      do: {:error, :indeterminate},
      else: result
  end

  @spec resumable?(term()) :: boolean()
  def resumable?(reason),
    do: reason not in [:conflict, :indeterminate] and not match?({:indeterminate, _}, reason)

  @spec error(term(), boolean()) :: {:error, %{reason: term(), resumable?: boolean()}}
  def error(reason, resumable?), do: {:error, %{reason: reason, resumable?: resumable?}}

  @spec snapshot(Jido.Agent.t(), non_neg_integer()) :: %{agent: Jido.Agent.t(), state_version: non_neg_integer()}
  def snapshot(agent, revision), do: %{agent: agent, state_version: revision}

  @doc false
  @spec persistence_mode(:ets.tid(), :create | :restore) :: :create | :restore
  def persistence_mode(state, requested) do
    lifetime = :ets.lookup_element(state, :durable_lifetime, 2)

    if :atomics.get(lifetime, 1) == 1 or not :ets.insert_new(state, {:durable_started, true}),
      do: :restore,
      else: requested
  end

  @doc false
  @spec restore(:ets.tid(), Jido.Agent.t(), non_neg_integer(), non_neg_integer()) :: true
  def restore(state, agent, revision, agent_revision) do
    # The parent child specification retains this reference across root loss.
    # A separate start has a new reference and still enforces strict :create.
    lifetime = :ets.lookup_element(state, :durable_lifetime, 2)
    :atomics.put(lifetime, 1, 1)
    :ets.insert(state, [{:checkpoint, agent, revision}, {:agent_revision, agent_revision}])
  end

  @spec durable_instruction(term()) ::
          {:ok, Jido.Instruction.t()} | {:error, Jido.Error.ValidationError.t()}
  def durable_instruction(%{instruction: %Jido.Instruction{} = instruction}),
    do: {:ok, instruction}

  def durable_instruction(_prepared),
    do: Jido.Error.validation_result(:invalid_prepared_instruction, [], "Prepared Agent work has no instruction")

  @spec accept_continuation(map(), Jido.Agent.Runner.Prepared.t()) ::
          {:ok, Continuation.direct()} | {:error, term()}
  def accept_continuation(data, prepared) do
    with {:ok, instruction} <- durable_flow_instruction(prepared),
         {:ok, _params} <-
           Jido.Exec.Validation.input(instruction.target, instruction.params, %{
             phase: :flow_input
           }),
         do:
           Continuation.running(%{
             id: data.active.turn_id,
             signal: data.active.source_signal,
             admitted_signal: prepared.signal,
             context:
               Map.drop(prepared.instruction.context, [
                 :agent_id,
                 :agent_module,
                 :agent_signal_source,
                 :agent_state,
                 :agent_topology,
                 :plugin_inputs,
                 :signal,
                 :turn_id,
                 :trace_context
               ]),
             plugin_inputs: Jido.Plugin.Input.checkpoint(prepared.instruction.context.plugin_inputs),
             target: instruction.target,
             expires_at: continuation_expiry(data.active),
             result_handoff: Map.get(data.active, :result_handoff, false)
           })
  end

  @spec restore_continuation(Jido.Agent.t(), map(), map(), term()) ::
          {:ok, Jido.Agent.Runner.Prepared.t()}
          | {:error, term()}
          | {:error, Jido.Agent.Runner.stage(), term()}
  def restore_continuation(agent, receipt, context, specs) do
    with {:ok, command} <-
           Jido.AgentServer.Command.new_trusted_agent(agent, receipt.admitted_signal, context),
         command = %{command | plugin_inputs: receipt.plugin_inputs},
         {:ok, prepared} <-
           Jido.Agent.Runner.prepare_admitted(
             command,
             receipt.signal,
             [],
             specs
           ),
         {:ok, instruction} <- durable_flow_instruction(prepared),
         :ok <- Continuation.compatible(receipt, instruction),
         do: {:ok, prepared}
  end

  @spec accept_handoff(map(), Jido.Instruction.t()) ::
          {:ok, Continuation.accepted_handoff()} | {:error, term()}
  def accept_handoff(data, %Jido.Instruction{} = instruction) do
    with {:ok, receipt} <-
           Continuation.accept_handoff(%{
             id: data.active.handoff_id,
             signal: data.active.source_signal,
             context: data.active.turn_context,
             instruction: instruction,
             chain_id: data.active.chain_id,
             chain_order: data.active.chain_order + 1,
             predecessor_id: data.active.turn_id,
             result_handoff: Map.get(data.active, :result_handoff, false)
           }),
         do: validate_continuation_receipt(data, receipt)
  end

  @spec release_handoff(map(), Continuation.accepted_handoff(), Jido.Agent.Runner.Prepared.t()) ::
          {:ok, Continuation.released_handoff()} | {:error, term()}
  def release_handoff(data, receipt, prepared) do
    with {:ok, released} <-
           Continuation.release_handoff(receipt, %{
             expires_at: continuation_expiry(data.active),
             admitted_signal: prepared.signal,
             plugin_inputs: Jido.Plugin.Input.checkpoint(prepared.instruction.context.plugin_inputs)
           }),
         do: validate_continuation_receipt(data, released)
  end

  @spec restore_handoff(Jido.Agent.t(), map(), map(), term()) ::
          {:ok, Jido.Agent.Runner.Prepared.t()}
          | {:error, term()}
          | {:error, Jido.Agent.Runner.stage(), term()}
  def restore_handoff(agent, receipt, context, specs) do
    with {:ok, command} <-
           Jido.AgentServer.Command.new_trusted_agent(agent, receipt.admitted_signal, context),
         command = %{command | plugin_inputs: receipt.plugin_inputs},
         {:ok, prepared} <-
           Jido.Agent.Runner.prepare_admitted_handoff(
             command,
             receipt.signal,
             receipt.instruction,
             [],
             specs
           ),
         :ok <- Continuation.compatible(receipt, receipt.instruction) do
      {:ok, prepared}
    end
  end

  @spec validate_continuation(Jido.Agent.t(), map() | nil) ::
          :ok | {:error, term()} | {:error, Jido.Agent.Runner.stage(), term()}
  def validate_continuation(agent, %{status: status} = receipt)
      when status in [:running, :released] do
    with {:ok, specs} <- Jido.Plugin.Normalizer.normalize_all(Jido.Agent.Plugin.declarations(agent)),
         {:ok, _prepared} <-
           if(status == :running,
             do: restore_continuation(agent, receipt, receipt.context, specs),
             else: restore_handoff(agent, receipt, receipt.context, specs)
           ),
         do: :ok
  end

  def validate_continuation(_agent, _receipt), do: :ok

  @spec collect_execution(map()) :: :ok | {:error, term()}
  def collect_execution(data) do
    state = data.activation_state
    turn_id = data.active.turn_id
    ContinuationStore.collect(data.jido, data.active.worker_id, fn -> mark_execution_collected(state, turn_id) end)
  end

  @spec retry_execution_cleanup(map(), [String.t()]) :: :ok | DynamicSupervisor.on_start_child()
  def retry_execution_cleanup(_data, []), do: :ok

  def retry_execution_cleanup(data, turn_ids) do
    # A Store can block. The collector runs independently of Agent readiness.
    jido = data.jido
    config = data.persistence
    state = data.activation_state
    ids = Enum.map(turn_ids, &{&1, execution_identity(data, &1)})

    Task.Supervisor.start_child(Jido.Instance.Names.task_supervisor(jido), fn ->
      Enum.each(ids, &collect_execution(&1, jido, config, state))
    end)
  end

  defp collect_execution({turn_id, id}, jido, config, state) do
    with :ok <- ContinuationStore.collect_committed(jido, id, config),
         do: mark_execution_collected(state, turn_id)
  end

  defp mark_execution_collected(state, turn_id) do
    :ets.insert(state, {{:execution_collected, turn_id}, true})
    :ok
  rescue
    ArgumentError -> :ok
  end

  @spec execution_identity(map()) :: {:jido_execution, term(), term(), String.t(), String.t()}
  def execution_identity(data), do: execution_identity(data, data.active.turn_id)

  defp execution_identity(data, turn_id),
    do:
      {:jido_execution, Jido.Instance.RuntimeStore.instance_namespace(data.jido), data.partition, data.agent.id,
       turn_id}

  @spec prepare_execution(map(), map(), pid()) :: :ok | {:error, term()}
  def prepare_execution(data, receipt, owner) do
    id = execution_identity(data)

    # A retry can find an orphaned preparation written before Agent acceptance.
    # Keep the preparation stable across attempts. The Agent receipt holds the
    # admitted Signal, Plugin input, and expiry for the attempt that commits.
    preparation =
      if data.active.topology_acceptance,
        do: %{topology_handoff_id: receipt.id, signal: receipt.signal},
        else: receipt

    with :ok <- ContinuationStore.register(data.jido, id, data.persistence, owner),
         do: ContinuationStore.prepare(data.jido, id, preparation)
  end

  @spec start_execution(map(), pid(), keyword(), map()) :: term()
  def start_execution(data, owner, hooks, policy) do
    id = execution_identity(data)

    on_started = fn worker ->
      ServerSupervisor.remember_execution(data.activation_state, data.runner, id, worker)
    end

    with {:ok, instruction} <- durable_instruction(data.active.prepared) do
      DurableRuntime.open(
        data.runner,
        id,
        instruction,
        data.active.prepared.instruction.context,
        instance: data.jido,
        persistence: data.persistence,
        owner: owner,
        hooks: hooks,
        policy: policy,
        max_concurrency: Keyword.get(data.exec_opts, :max_concurrency, 1),
        notify: fn -> send(owner, {:durable_advance, data.active.turn_id}) end,
        on_started: on_started
      )
    end
  end

  @spec advance_execution(module(), term()) :: term()
  defdelegate advance_execution(runner, id), to: DurableRuntime, as: :advance

  @spec suspend_execution(module(), term()) :: :ok | {:error, term()}
  defdelegate suspend_execution(runner, id), to: DurableRuntime, as: :suspend

  @spec deliver_wait_input(map(), term()) :: :ok | {:error, term()}
  def deliver_wait_input(data, input) do
    DurableRuntime.accept_input(
      data.jido,
      data.active.worker_id,
      data.persistence,
      input,
      owner: self()
    )
  end

  @spec invalid_options(String.t()) :: {:error, Jido.Error.ValidationError.t()}
  def invalid_options(message),
    do: {:error, Jido.Error.validation_error(message, kind: :config)}

  defp durable_flow_instruction(prepared) do
    case durable_instruction(prepared) do
      {:ok, %{kind: :flow} = instruction} -> {:ok, instruction}
      {:ok, _instruction} -> {:error, :not_durable_flow}
      error -> error
    end
  end

  defp continuation_expiry(%{deadline: :infinity}), do: :infinity

  defp continuation_expiry(%{deadline: deadline}) do
    System.system_time(:millisecond) +
      max(0, deadline - System.monotonic_time(:millisecond))
  end

  defp validate_continuation_receipt(%{persistence: persistence}, receipt)
       when persistence in [nil, false],
       do: {:ok, receipt}

  defp validate_continuation_receipt(_data, receipt) do
    with :ok <- Jido.Codec.Term.validate(receipt, :server_turn), do: {:ok, receipt}
  end

  # An accepted Handoff proves that the predecessor commit is durable. It does
  # not prove that predecessor effects finished. Recovery must not replay those
  # effects or start the successor across that uncertain boundary.
  defp settle_unreleased_handoff(data, config, agent, revision, %{status: :accepted} = turn) do
    failed = Continuation.put_status!(turn, :failed)
    runtime = %{data | persistence: config}

    with :ok <- save(runtime, agent, revision + 1, revision, failed),
         do: {:ok, revision + 1, failed}
  end

  defp settle_unreleased_handoff(_data, _config, _agent, revision, turn),
    do: {:ok, revision, turn}

  defp persistence_options(data), do: [instance: data.jido, partition: data.partition]
  defp persistence_enabled?(source), do: source not in [nil, false]

  defp validate_exec(opts) do
    if unique_keyword?(opts) and Keyword.keys(opts) -- @exec_keys == [] and
         Enum.all?(opts, fn {key, value} -> valid_exec?(key, value) end),
       do: :ok,
       else: invalid_options("invalid exec_opts")
  end

  defp valid_exec?(:timeout, value), do: validate_wait(value) == :ok

  defp valid_exec?(key, value) when key in [:base_delay_ms, :max_delay_ms],
    do: value != :infinity and validate_wait(value) == :ok

  defp valid_exec?(key, value) when key in [:max_attempts, :max_concurrency],
    do: is_integer(value) and value > 0

  defp valid_exec?(:backoff, value), do: value in [:none, :linear, :exponential, :jitter]

  defp valid_exec?(:hooks, hooks) do
    unique_keyword?(hooks) and
      Enum.all?(hooks, fn {key, fun} ->
        case Keyword.fetch(@hook_arities, key) do
          {:ok, arity} -> is_function(fun, arity)
          :error -> false
        end
      end)
  end

  defp safe_hook(:transform_runnables, fun),
    do: fn runnables, state -> invoke_hook(fun, [runnables, state], runnables) end

  defp safe_hook(:on_dispatch, fun),
    do: fn runnable, state -> invoke_hook(fun, [runnable, state], :ok) end

  defp safe_hook(:on_idle, fun), do: fn state -> invoke_hook(fun, [state], :ok) end

  defp safe_hook(_name, fun),
    do: fn first, second, state -> invoke_hook(fun, [first, second, state], :ok) end

  defp invoke_hook(fun, args, fallback) do
    apply(fun, args)
  catch
    _, _ ->
      Logger.warning("AgentServer execution hook failed")
      fallback
  end

  defp operation_pid(nil), do: nil
  defp operation_pid(operation), do: operation.task.pid
end
