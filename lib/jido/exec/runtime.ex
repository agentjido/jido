defmodule Jido.Exec.Runtime do
  @moduledoc false

  alias Jido.Error
  alias Jido.Exec.{Validation, Wait}
  alias Jido.Flow.Preparation
  alias Jido.Instruction
  alias Runic.TaskScope
  alias Runic.Workflow
  alias Runic.Workflow.Events.{ActivationConsumed, FactProduced}
  alias Runic.Workflow.{Fact, Invokable, Runnable, SchedulerPolicy}

  @typep local_type :: :pid | :port | :reference | :function
  @type deadline :: :infinity | {integer(), non_neg_integer()}
  @max_receive_timeout 4_294_967_295

  @reserved [
    :__jido_exec_max_concurrency__,
    :__jido_exec_policy__,
    :__jido_exec_deadline_at__,
    :__jido_exec_invoke_depth__,
    :__jido_wait_host__,
    :__jido_wait_result__,
    :__jido_tool_recorder__,
    :jido_exec_capabilities
  ]

  @max_concurrency_key {__MODULE__, :max_concurrency}
  @quiet_failure_log_key {__MODULE__, :quiet_failure_log}
  @execution_option_keys [
    :timeout,
    :max_attempts,
    :backoff,
    :base_delay_ms,
    :max_delay_ms,
    :max_concurrency
  ]
  @policy_keys [
    :timeout_ms,
    :max_retries,
    :backoff,
    :base_delay_ms,
    :max_delay_ms,
    :on_failure,
    :retry_if
  ]

  # Runic adds Join and InputBinding nodes to connect a graph. They run no
  # caller code, so the attempt policy covers only the nodes that Jido compiles.
  # A finite timeout then starts one task for each of those nodes.
  @policy_nodes [
    Jido.Exec.Node.Action,
    Jido.Exec.Node.Choice,
    Jido.Exec.Node.Handoff,
    Jido.Exec.Node.Input,
    Jido.Exec.Node.Invoke,
    Jido.Exec.Node.Iterate,
    Jido.Exec.Node.Map,
    Jido.Exec.Node.Output,
    Jido.Exec.Node.Parallel,
    Jido.Exec.Node.Reduce,
    Jido.Exec.Node.Scope,
    Jido.Exec.Node.Subflow,
    Jido.Exec.Node.Wait
  ]

  @doc false
  @spec execution_options(keyword(), keyword()) ::
          {:ok, SchedulerPolicy.t(), pos_integer()} | {:error, Exception.t()}
  def execution_options(opts, defaults \\ []) do
    with :ok <- validate_execution_keys(opts) do
      build_scheduler_policy(opts, defaults)
    end
  end

  defp build_scheduler_policy(opts, defaults) do
    timeout = option(opts, defaults, :timeout, :infinity)
    max_attempts = option(opts, defaults, :max_attempts, 1)
    backoff = option(opts, defaults, :backoff, :none)
    base_delay_ms = option(opts, defaults, :base_delay_ms, 0)
    max_delay_ms = option(opts, defaults, :max_delay_ms, 0)
    max_concurrency = option(opts, defaults, :max_concurrency, 1)

    cond do
      timeout != :infinity and not receive_timeout?(timeout) ->
        option_error("timeout must be a non-negative receive timeout or :infinity")

      not positive_integer?(max_attempts) ->
        option_error("max_attempts must be a positive integer")

      backoff not in [:none, :linear, :exponential, :jitter] ->
        option_error("invalid backoff policy")

      not non_negative_integer?(base_delay_ms) ->
        option_error("base_delay_ms must be non-negative")

      not non_negative_integer?(max_delay_ms) ->
        option_error("max_delay_ms must be non-negative")

      not positive_integer?(max_concurrency) ->
        option_error("max_concurrency must be a positive integer", %{
          option: :max_concurrency,
          value: max_concurrency
        })

      true ->
        {:ok,
         %SchedulerPolicy{
           timeout_ms: timeout,
           max_retries: max_attempts - 1,
           backoff: backoff,
           base_delay_ms: base_delay_ms,
           max_delay_ms: max_delay_ms,
           on_failure: :halt,
           retry_if: {Jido.Error, :retryable?, []}
         }, max_concurrency}
    end
  end

  defp validate_execution_keys(opts) do
    keys = if Keyword.keyword?(opts), do: Keyword.keys(opts), else: []

    cond do
      not Keyword.keyword?(opts) ->
        option_error("execution options must be a keyword list")

      keys != Enum.uniq(keys) ->
        option_error("execution option keys must be unique")

      keys -- @execution_option_keys != [] ->
        option_error("unknown execution options", %{options: keys -- @execution_option_keys})

      true ->
        :ok
    end
  end

  @doc false
  @spec execution_policy(keyword(), keyword()) :: {:ok, map()} | {:error, Exception.t()}
  def execution_policy(opts, defaults \\ []) do
    with {:ok, policy, _max_concurrency} <- execution_options(opts, defaults) do
      {:ok, policy_map(policy)}
    end
  end

  @doc false
  @spec immediate_policies(SchedulerPolicy.t()) :: [{{:type, [module()]}, map()}]
  def immediate_policies(%SchedulerPolicy{} = policy), do: [{{:type, @policy_nodes}, policy_map(policy)}]

  defp policy_map(policy), do: policy |> Map.from_struct() |> Map.take(@policy_keys)

  @doc false
  @spec immediate_options(keyword(), pos_integer()) ::
          {:ok, SchedulerPolicy.t(), pos_integer(), deadline(), GenServer.server()}
          | {:error, Exception.t()}
  def immediate_options(opts, default_concurrency) do
    started = System.monotonic_time(:millisecond)

    cond do
      not Keyword.keyword?(opts) ->
        option_error("execution options must be a keyword list")

      duplicate_keys?(opts) ->
        option_error("execution option keys must be unique")

      true ->
        {deadline_ms, opts} = Keyword.pop_first(opts, :deadline_ms, :infinity)
        {supervisor, opts} = Keyword.pop_first(opts, :task_supervisor, Jido.Exec.TaskSupervisor)

        with {:ok, deadline} <- deadline(deadline_ms, started),
             :ok <- validate_supervisor(supervisor),
             {:ok, policy, limit} <- execution_options(opts, max_concurrency: default_concurrency) do
          {:ok, policy, limit, deadline, supervisor}
        end
    end
  end

  defp duplicate_keys?(opts) do
    keys = Keyword.keys(opts)
    keys != Enum.uniq(keys)
  end

  defp deadline(:infinity, _started), do: {:ok, :infinity}

  defp deadline(ms, started) when is_integer(ms) and ms in 0..@max_receive_timeout,
    do: {:ok, {started + ms, ms}}

  defp deadline(_ms, _started),
    do: option_error("deadline_ms must be a non-negative receive timeout or :infinity")

  defp validate_supervisor(name) when is_atom(name) and name not in [nil, true, false], do: :ok
  defp validate_supervisor(pid) when is_pid(pid) and node(pid) == node(), do: :ok
  defp validate_supervisor(_), do: option_error("task_supervisor must be a local name or PID")

  @doc false
  @spec workflow_execution(map(), boolean()) :: {map(), keyword()}
  def workflow_execution(runtime, parallel?) when is_map(runtime) and is_boolean(parallel?) do
    limit =
      case Map.get(runtime, :__jido_exec_max_concurrency__, 1) do
        value when is_integer(value) and value > 0 -> value
        _value -> 1
      end

    {react_opts, component_limit} =
      if parallel? and limit > 1,
        do: {[async: true, max_concurrency: limit], 1},
        else: {[], limit}

    opts =
      [runnable_order: &Jido.Exec.Result.runnable_order/1] ++
        policy_options(runtime) ++
        react_opts ++
        runtime_deadline_options(runtime)

    {Map.put(runtime, :__jido_exec_max_concurrency__, component_limit), opts}
  end

  # `Runic.Workflow.execute/3` observes the run itself, so the workflow that
  # it returns keeps no event log.
  @doc false
  @spec execute(Workflow.t(), term(), map(), boolean()) :: Jido.Exec.exec_result()
  def execute(%Workflow{} = workflow, params, runtime, parallel?) do
    {context, opts} = workflow_execution(runtime, parallel?)

    {workflow, observation} =
      workflow
      |> Workflow.put_run_context(%{_global: context})
      |> Workflow.execute(Jido.Exec.Fact.local_value(params), opts)

    Jido.Exec.Result.project(workflow, observation)
  end

  defp policy_options(%{__jido_exec_policy__: policies}) when is_list(policies),
    do: [scheduler_policies: policies]

  defp policy_options(_runtime), do: []

  defp runtime_deadline_options(%{__jido_exec_deadline_at__: at}) when is_integer(at),
    do: [deadline_at: at]

  defp runtime_deadline_options(_runtime), do: []

  defp option(opts, defaults, key, fallback) do
    if Keyword.keyword?(opts),
      do: Keyword.get(opts, key, Keyword.get(defaults, key, fallback)),
      else: fallback
  end

  defp positive_integer?(value), do: is_integer(value) and value > 0
  defp non_negative_integer?(value), do: is_integer(value) and value >= 0
  defp receive_timeout?(value), do: is_integer(value) and value in 0..@max_receive_timeout
  defp option_error(message, details \\ %{}), do: {:error, Error.config_error(message, details)}

  @doc false
  @spec user_context(map()) :: map()
  def user_context(context) do
    waits? = Map.has_key?(context, :__jido_wait_host__)
    context = caller_context(context)

    if waits?,
      do: Map.put(context, :jido_exec_capabilities, [:waits]),
      else: context
  end

  @doc false
  @spec caller_context(map()) :: map()
  def caller_context(context), do: Map.drop(context, @reserved)

  @doc false
  @spec tool_recorder() :: term()
  def tool_recorder, do: Process.get({__MODULE__, :tool_recorder})

  @doc false
  @spec inherit_tool_recorder(map()) :: map()
  def inherit_tool_recorder(context) do
    case tool_recorder() do
      nil -> context
      recorder -> Map.put(context, :__jido_tool_recorder__, recorder)
    end
  end

  @doc false
  @spec with_tool_recorder(term(), (-> result)) :: result when result: term()
  def with_tool_recorder(nil, work), do: work.()

  def with_tool_recorder(recorder, work) do
    key = {__MODULE__, :tool_recorder}
    previous = Process.put(key, recorder)

    try do
      work.()
    after
      if is_nil(previous), do: Process.delete(key), else: Process.put(key, previous)
    end
  end

  @doc false
  @spec with_execution_context(map(), (-> term())) :: term()
  def with_execution_context(context, work) when is_map(context) and is_function(work, 0) do
    previous = Process.get(@max_concurrency_key)
    Process.put(@max_concurrency_key, Map.get(context, :__jido_exec_max_concurrency__, 1))

    try do
      work.()
    after
      if is_nil(previous),
        do: Process.delete(@max_concurrency_key),
        else: Process.put(@max_concurrency_key, previous)
    end
  end

  # Runic logs each failed runnable at `:warning` with its node and error, and
  # both can hold caller values. The caller already receives the error, so the
  # process that applies runnables keeps that line out of the logs.
  @doc false
  @spec quiet_failure_log() :: :ok
  def quiet_failure_log do
    Process.put(@quiet_failure_log_key, true)
    Logger.put_process_level(self(), :error)
  end

  # Action callbacks and telemetry handlers can run in that same process. They
  # keep the application's log level.
  @doc false
  @spec with_application_logging((-> result)) :: result when result: term()
  def with_application_logging(work) when is_function(work, 0) do
    if Process.delete(@quiet_failure_log_key) do
      Logger.delete_process_level(self())

      try do
        work.()
      after
        quiet_failure_log()
      end
    else
      work.()
    end
  end

  @doc false
  @spec with_quiet_failure_logging((-> result)) :: result when result: term()
  def with_quiet_failure_logging(work) when is_function(work, 0) do
    if Process.get(@quiet_failure_log_key) do
      work.()
    else
      quiet_failure_log()

      try do
        work.()
      after
        Process.delete(@quiet_failure_log_key)
        Logger.delete_process_level(self())
      end
    end
  end

  @doc false
  @spec max_concurrency() :: pos_integer()
  def max_concurrency do
    case Process.get(@max_concurrency_key, 1) do
      value when is_integer(value) and value > 0 -> value
      _value -> 1
    end
  end

  @doc false
  @spec run(GenServer.server(), deadline(), (-> term())) :: term()
  def run(task_supervisor, deadline, work) do
    trace_context = Jido.Trace.Context.capture()
    tool_recorder = tool_recorder()
    supervisor = if TaskScope.current(), do: nil, else: task_supervisor

    if remaining(deadline) == 0 do
      deadline_error(deadline)
    else
      run = fn -> run_before_deadline(deadline, tool_recorder, work) end
      traced = fn -> Jido.Trace.Context.with_context(trace_context, run) end

      TaskScope.with_scope(&run_scoped(&1, supervisor, deadline, traced))
    end
  rescue
    exception ->
      {:error, execution_task_error(exception)}
  catch
    kind, reason ->
      {:error, execution_task_error({kind, reason})}
  end

  defp run_before_deadline(deadline, tool_recorder, work) do
    if remaining(deadline) == 0,
      do: deadline_error(deadline),
      else: with_tool_recorder(tool_recorder, work)
  end

  defp run_scoped(scope, supervisor, deadline, work)
       when not is_nil(supervisor) and deadline != :infinity do
    # Waiting on an external supervisor must also be cancellable.
    run_task(scope, nil, deadline, fn -> run_task(scope, supervisor, deadline, work) end)
  end

  defp run_scoped(scope, supervisor, deadline, work), do: run_task(scope, supervisor, deadline, work)

  defp run_task(scope, supervisor, deadline, work) do
    monitor = Process.monitor(scope)

    try do
      {handle, _pid} = TaskScope.dispatch(scope, work, supervisor)
      await(scope, monitor, handle, deadline)
    catch
      :exit, {:task_dispatch_failed, :max_children} ->
        {:error, Error.execution_error("Exec has reached its admission limit", %{reason: :exec_overloaded})}

      :exit, {:noproc, {GenServer, :call, [^supervisor | _]}} when not is_nil(supervisor) ->
        {:error,
         Error.execution_error("Exec task supervisor is not running", %{
           reason: :task_supervisor_unavailable,
           task_supervisor: supervisor,
           retry: false
         })}
    after
      Process.demonitor(monitor, [:flush])
    end
  end

  defp await(scope, monitor, handle, deadline) do
    receive do
      {^handle, result} ->
        if remaining(deadline) == 0, do: deadline_error(deadline), else: result

      {:DOWN, ^handle, :process, _pid, reason} ->
        {:error, execution_task_error(reason)}

      {:DOWN, ^monitor, :process, ^scope, reason} ->
        {:error, execution_task_error({:scope_exited, reason})}
    after
      remaining(deadline) ->
        :ok = TaskScope.cancel(scope, handle)

        # A result or exit can reach the mailbox just before the cancellation reply.
        receive do
          {^handle, _result} -> :ok
          {:DOWN, ^handle, :process, _pid, _reason} -> :ok
        after
          0 -> :ok
        end

        deadline_error(deadline)
    end
  end

  defp remaining(:infinity), do: :infinity
  defp remaining({at, _ms}), do: max(at - System.monotonic_time(:millisecond), 0)

  defp deadline_error({_at, ms}) do
    {:error, Error.timeout_error("Exec deadline exceeded", %{timeout: ms, phase: :exec_deadline, retry: false})}
  end

  @doc false
  @spec map_items(Enumerable.t(), pos_integer(), (term() -> tuple())) :: [tuple()]
  def map_items(items, limit, work) do
    trace_context = Jido.Trace.Context.capture()

    results =
      TaskScope.async_reduce(
        items,
        fn item -> Jido.Trace.Context.with_context(trace_context, fn -> work.(item) end) end,
        [],
        fn
          {:ok, outcome}, acc -> [outcome | acc]
          {:exit, {item, reason}}, acc -> [{:task_exit, item, reason} | acc]
        end,
        max_concurrency: limit,
        timeout: :infinity,
        zip_input_on_exit: true
      )

    Enum.reverse(results)
  end

  @doc false
  @spec first_success([term()], (term() -> {:ok, term(), [term()]} | {:error, term()})) ::
          {:ok, term(), [term()]} | {:error, term()}
  def first_success(items, work) do
    limit = max_concurrency()
    trace = Jido.Trace.Context.capture()
    winner = make_ref()
    {:ok, scope} = TaskScope.start(owner: self())

    try do
      {_index, error} =
        TaskScope.within(scope, fn ->
          TaskScope.async_reduce(
            Enum.with_index(items),
            fn {item, index} ->
              Jido.Trace.Context.with_context(trace, fn -> {index, work.(item)} end)
            end,
            {length(items), nil},
            fn
              {:ok, {_index, {:ok, _value, _effects} = result}}, _first -> throw({winner, result})
              {:ok, {index, {:error, error}}}, first -> earlier_failure(first, index, error)
              {:exit, {{_item, index}, reason}}, first -> earlier_failure(first, index, execution_task_error(reason))
            end,
            ordered: false,
            max_concurrency: limit,
            timeout: :infinity,
            zip_input_on_exit: true
          )
        end)

      {:error, error}
    catch
      {^winner, result} -> result
    after
      TaskScope.close(scope)
    end
  end

  defp earlier_failure({first_index, _} = first, index, error) do
    if index < first_index, do: {index, error}, else: first
  end

  defp execution_task_error(reason) do
    Jido.Error.execution_error("Exec task exited", %{
      phase: :execution_task,
      reason: reason
    })
  end

  @doc false
  @spec flow_instruction(Jido.Instruction.t()) ::
          {:ok, Jido.Instruction.t()} | {:error, Exception.t()}
  def flow_instruction(%Instruction{kind: :flow} = instruction), do: {:ok, instruction}

  def flow_instruction(%Instruction{kind: :action, target: action} = instruction) do
    with {:ok, flow} <- Jido.Flow.from_action(action) do
      {:ok, %{instruction | kind: :flow, target: flow}}
    end
  end

  @doc false
  @spec portable(Jido.Instruction.t()) :: :ok | {:error, Exception.t()}
  def portable(%Instruction{} = instruction) do
    with :ok <- validate_local(instruction.params, :params),
         :ok <- validate_local(instruction.metadata, :metadata) do
      validate_local(instruction.context, :context)
    end
  end

  @doc false
  @spec handoff(term(), term()) :: {:ok, Instruction.t()} | {:error, Exception.t()}
  def handoff(target, params) do
    with {:ok, instruction} <- Instruction.resolve(target, params),
         :ok <- unbound_handoff(instruction),
         :ok <- validate_handoff_target(instruction),
         :ok <- validate_local(instruction.params, :handoff_input),
         {:ok, validated} <- Validation.input(instruction.target, instruction.params),
         :ok <- validate_local(validated, :handoff_input) do
      {:ok, instruction}
    end
  end

  @doc false
  @spec validate_local(term(), atom()) :: :ok | {:error, Exception.t()}
  def validate_local(value, field) do
    case walk_local(value, [field]) do
      :ok ->
        :ok

      {:error, type, path} ->
        {:error,
         Error.execution_error("durable execution data contains a process-local value", %{
           phase: :durability,
           reason: :non_portable_durable_value,
           type: type,
           path: path,
           retry: false
         })}
    end
  end

  @spec walk_local(term(), [term()]) :: :ok | {:error, local_type(), [term()]}
  defp walk_local(term, path)
       when is_pid(term) or is_reference(term) or is_port(term) or is_function(term),
       do: {:error, local_type(term), Enum.reverse(path)}

  defp walk_local(term, path) when is_map(term) do
    term
    |> Map.to_list()
    |> Enum.reduce_while(:ok, fn {key, value}, :ok ->
      with :ok <- walk_local(key, [:key | path]),
           :ok <- walk_local(value, [key | path]) do
        {:cont, :ok}
      else
        {:error, _type, _path} = error -> {:halt, error}
      end
    end)
  end

  defp walk_local(term, path) when is_tuple(term) do
    term
    |> Tuple.to_list()
    |> Enum.with_index()
    |> Enum.reduce_while(:ok, fn {value, index}, :ok ->
      case walk_local(value, [index | path]) do
        :ok -> {:cont, :ok}
        {:error, _type, _path} = error -> {:halt, error}
      end
    end)
  end

  defp walk_local([], _path), do: :ok
  defp walk_local([_head | _tail] = term, path), do: walk_local_list(term, path, 0)
  defp walk_local(_term, _path), do: :ok

  defp walk_local_list([], _path, _index), do: :ok

  defp walk_local_list([value | rest], path, index) do
    case walk_local(value, [index | path]) do
      :ok when is_list(rest) -> walk_local_list(rest, path, index + 1)
      :ok -> walk_local(rest, [:tail | path])
      {:error, _type, _path} = error -> error
    end
  end

  defp local_type(term) when is_pid(term), do: :pid
  defp local_type(term) when is_port(term), do: :port
  defp local_type(term) when is_reference(term), do: :reference
  defp local_type(term) when is_function(term), do: :function

  defp unbound_handoff(%Instruction{context: context, metadata: metadata})
       when map_size(context) == 0 and map_size(metadata) == 0,
       do: :ok

  defp unbound_handoff(_instruction) do
    {:error,
     Error.config_error("handoff target must not bind runtime context or metadata", %{
       reason: :bound_handoff_runtime
     })}
  end

  defp validate_handoff_target(%Instruction{kind: :action} = instruction),
    do: Instruction.validate_resolved(instruction)

  defp validate_handoff_target(%Instruction{kind: :flow} = instruction) do
    stack =
      if is_atom(instruction.target) and not is_nil(instruction.target),
        do: [instruction.target],
        else: []

    with :ok <- Instruction.validate_resolved(instruction),
         {:ok, flow} <- Preparation.from_instruction(instruction),
         {:ok, _attrs, _analysis, _children} <- Preparation.prepare(flow, stack, %{}),
         do: :ok
  end

  @doc false
  @spec wait_context(map(), term(), Wait.clock()) :: map()
  def wait_context(context, execution_id, clock) when is_map(context) do
    Map.put(context, :__jido_wait_host__, %{execution_id: execution_id, clock: clock})
  end

  @doc false
  @spec pending_waits(Workflow.t()) :: [Wait.t()]
  def pending_waits(workflow) do
    closed = MapSet.new(wait_records(workflow, :jido_wait_resolution), & &1.wait_id)

    workflow
    |> wait_records(:jido_wait_request)
    |> Enum.reject(&MapSet.member?(closed, &1.id))
    |> Enum.sort_by(&{&1.path, &1.id})
    |> Enum.map(&Wait.from_record!/1)
  end

  @doc false
  @spec next_wait_deadline(Workflow.t()) :: non_neg_integer() | nil
  def next_wait_deadline(workflow), do: workflow |> pending_waits() |> Wait.next_deadline()

  @doc false
  @spec resolve_wait(Workflow.t(), Wait.id(), [Wait.candidate()], non_neg_integer()) ::
          {:ok, Workflow.t()} | {:error, Exception.t()}
  def resolve_wait(workflow, wait_id, candidates, now) when is_integer(now) and now >= 0 do
    with :ok <- Wait.validate_candidates(candidates) do
      requests = wait_records(workflow, :jido_wait_request)
      closed = wait_records(workflow, :jido_wait_resolution)

      cond do
        Enum.any?(closed, &(&1.wait_id == wait_id)) ->
          {:ok, workflow}

        request = Enum.find(requests, &(&1.id == wait_id)) ->
          choose_wait(workflow, request, candidates, now)

        true ->
          wait_error(:stale_target)
      end
    end
  end

  def resolve_wait(_workflow, _wait_id, _candidates, _now), do: wait_error(:invalid_clock)

  defp choose_wait(workflow, request, candidates, now) do
    wait = Wait.from_record!(request)

    case Wait.choose(wait, candidates, now) do
      nil -> {:ok, workflow}
      choice -> complete_wait(workflow, request, wait, choice)
    end
  end

  defp complete_wait(workflow, record, wait, choice) do
    node = Map.fetch!(workflow.graph.vertices, record.node_hash)
    fact = Map.fetch!(workflow.graph.vertices, record.input_id)

    with {:ok, runnable} <- Invokable.prepare(node, workflow, fact) do
      output =
        Jido.Exec.Fact.child(fact,
          value: %{value: Wait.result(wait, choice), effects: [], control: :none},
          ancestry: {node.hash, fact.hash}
        )

      resolution =
        Fact.new(
          value: %{
            type: :jido_wait_resolution,
            version: 1,
            wait_id: wait.id,
            path: wait.path,
            selected: choice.option.name,
            accepted_at: choice.at,
            input_id: if(choice.input, do: choice.input.id)
          },
          meta: %{jido_wait_record: true},
          ancestry: {node.hash, fact.hash}
        )

      events = [
        FactProduced.new(output,
          producer_label: :produced,
          weight: runnable.context.ancestry_depth + 1
        ),
        %ActivationConsumed{fact_hash: fact.hash, node_hash: node.hash, from_label: :runnable},
        FactProduced.new(resolution, producer_label: :state_produced)
      ]

      {:ok, Workflow.apply_runnable(workflow, Runnable.complete(runnable, output, events))}
    end
  end

  defp wait_records(workflow, type) do
    for %Fact{meta: %{jido_wait_record: true}, value: %{type: ^type} = value} <-
          Workflow.facts(workflow),
        do: value
  end

  defp wait_error(reason),
    do: {:error, Jido.Error.config_error("wait operation rejected", %{reason: reason})}
end
