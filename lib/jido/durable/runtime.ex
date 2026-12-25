defmodule Jido.Durable.Runtime do
  @moduledoc false

  @wait_input_limit 1_024
  @max_routing_candidates 64
  # A chain of 32 Actions has three vertices per Action plus input and output routing.
  @max_ordered_vertices 128
  alias Jido.Exec.{Runtime, Wait}
  alias Jido.Persistence.ContinuationStore
  alias Runic.Runner
  alias Runic.Workflow
  alias Runic.Workflow.{CausalContext, Fact, Runnable, RunnableFailed}
  alias Runic.Workflow.Events.FactProduced

  @doc false
  @spec open(atom(), ContinuationStore.execution_id(), Jido.Instruction.t(), map(), keyword()) ::
          {:ok | :halted, pid(), ContinuationStore.execution_id()}
          | {:waiting, [Wait.t()], non_neg_integer() | nil}
          | {:error, term()}
  def open(runner, id, instruction, context, opts) do
    instance = Keyword.fetch!(opts, :instance)
    persistence = Keyword.fetch!(opts, :persistence)
    owner = Keyword.get(opts, :owner, self())
    registration = opts[:new_registration]
    hooks = Keyword.get(opts, :hooks, [])
    # Persist terminal runnable failures with the graph so they survive restore.
    policy = opts |> Keyword.fetch!(:policy) |> Map.put(:execution_mode, :durable)
    now = Keyword.get(opts, :now, now())
    max_concurrency = Keyword.get(opts, :max_concurrency, 1)
    on_started = Keyword.get(opts, :on_started, fn _worker -> :ok end)
    notify = Keyword.fetch!(opts, :notify)
    notify_join = if hooks == [], do: Keyword.get(opts, :notify_join)
    notify_component = Keyword.get(opts, :notify_component)

    options = [
      owner: owner,
      dispatch_mode: :manual,
      prepare_one: true,
      checkpoint_strategy: :manual,
      rehydration: :hybrid,
      scheduler_policies: [{:default, policy}],
      hooks: notifying_hooks(hooks, notify, notify_join, notify_component)
    ]

    with :ok <- validate_now(now),
         :ok <- cancel(runner, id),
         {:ok, workflow} <- Jido.Exec.compile(%{instruction | context: %{}}, []),
         {:ok, saved} <- register_workflow(instance, id, persistence, owner, now, registration) do
      options = order_joins(options, workflow, notify_join)

      options =
        Keyword.put(options, :run_context, %{
          _global:
            context
            |> wait_context(id, saved, now, max_concurrency)
            |> Map.put(:__jido_tool_recorder__, ContinuationStore.tool_recorder(instance, id))
        })

      if saved && not halted?(saved) && not Workflow.is_runnable?(saved) && Runtime.pending_waits(saved) != [] do
        waiting(saved)
      else
        runner
        |> resume_or_start_execution(id, {workflow, saved, registration}, instruction, options, on_started)
        |> resumed_execution(saved, id)
      end
    end
  end

  # A halt that this Worker restored does not stop its admission. The
  # caller must settle the execution without a step. A later halt stops
  # admission, and `advance/3` reports it as complete.
  defp resumed_execution({:ok, worker}, saved, id), do: {resume_status(saved), worker, id}
  defp resumed_execution(error, _saved, _id), do: error

  defp resume_status(saved), do: if(saved && halted?(saved), do: :halted, else: :ok)

  @doc false
  @spec advance(
          atom(),
          ContinuationStore.execution_id(),
          (-> :ok | {:error, term()}),
          boolean(),
          non_neg_integer() | :infinity
        ) ::
          :running | :complete | :paused | {:waiting, [Wait.t()], non_neg_integer() | nil} | {:error, term()}
  def advance(runner, id, before_step \\ fn -> :ok end, save? \\ true, budget \\ :infinity) do
    # Runic retains deferred join events. A binding or authored result
    # must be confirmed before the next component can start.
    with :ok <- if(save?, do: checkpoint(runner, id), else: :ok),
         :ok <- before_step.(),
         :ok <- check_budget(runner, id, budget) do
      step(runner, id)
    end
  end

  # Manual dispatch admits a single unit. After the last allowed component,
  # finish routing and output only while every candidate is internal.
  defp check_budget(runner, id, 0) do
    with {:ok, workflow} <- Runner.get_workflow(runner, id) do
      pending? =
        Enum.any?(Workflow.activation_descriptors(workflow), fn descriptor ->
          authored?(Map.fetch!(workflow.graph.vertices, descriptor.node_hash))
        end)

      if pending?, do: :paused, else: :ok
    end
  end

  defp check_budget(_runner, _id, _budget), do: :ok

  defp authored?(%{id: {:flow, _digest, _name}}), do: true
  defp authored?(_node), do: false

  defp step(runner, id) do
    case Runner.step(runner, id) do
      :ok ->
        :running

      {:error, :busy} ->
        :running

      {:error, :not_runnable} ->
        # Native work can finish between the read and the step. Confirm and
        # save the settled graph instead of using the earlier active view.
        settle_workflow(runner, id)

      # A halting failure stops admission in the Worker that ran it.
      {:error, :admission_stopped} ->
        :complete

      error ->
        error
    end
  end

  defp settle_workflow(runner, id) do
    with {:ok, settled} <- Runner.get_workflow(runner, id),
         :ok <- checkpoint(runner, id) do
      if halted?(settled) or Runtime.pending_waits(settled) == [], do: :complete, else: waiting(settled)
    end
  end

  defp checkpoint(runner, id) do
    case Runner.checkpoint(runner, id) do
      {:error, {:persistence_failed, :non_portable_flow_output}} -> {:error, :non_portable_flow_output}
      result -> result
    end
  end

  @doc false
  @spec halted?(Workflow.t()) :: boolean()
  def halted?(%Workflow{runnable_events: events}) do
    Enum.any?(events, &match?(%RunnableFailed{failure_action: :halt}, &1))
  end

  @doc false
  @spec suspend(atom(), ContinuationStore.execution_id()) :: :ok | {:error, term()}
  def suspend(runner, id) do
    case Runner.stop(runner, id, persist: false) do
      :ok -> :ok
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  @doc false
  @spec register(atom(), ContinuationStore.execution_id(), term(), pid()) :: :ok | :aborted | {:error, term()}
  def register(instance, id, persistence, owner \\ self()),
    do: ContinuationStore.register(instance, id, persistence, owner)

  @doc false
  @spec cancel(atom(), ContinuationStore.execution_id()) :: :ok | {:error, term()}
  def cancel(runner, id) do
    case Runner.cancel(runner, id) do
      :ok -> :ok
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  @doc false
  @spec accept_input(atom(), ContinuationStore.execution_id(), term(), Wait.input(), keyword()) ::
          :ok | :aborted | {:error, term()} | {:rejected, term()}
  def accept_input(instance, id, persistence, input, opts \\ []) do
    owner = Keyword.get(opts, :owner, self())
    now = Keyword.get(opts, :now, now())

    with :ok <- validate_now(now),
         :ok <- register(instance, id, persistence, owner) do
      case ContinuationStore.update_workflow(instance, id, &apply_wait_input(&1, input, now)) do
        {:ok, %Workflow{}} -> :ok
        {:ok, nil} -> {:error, :missing_wait_checkpoint}
        result -> result
      end
    end
  end

  defp apply_wait_input(workflow, input, now) do
    case accept_wait_input(workflow, input, now) do
      {:ok, next} -> {:ok, next}
      {:error, reason} -> {:rejected, reason}
    end
  end

  @doc false
  @spec wait_context(map(), term(), Workflow.t() | nil) :: map()
  def wait_context(context, execution_id, workflow) do
    wait_context(context, execution_id, workflow, now())
  end

  @doc false
  @spec wait_context(map(), term(), Workflow.t() | nil, non_neg_integer(), pos_integer()) :: map()
  def wait_context(context, execution_id, workflow, now, max_concurrency \\ 1) do
    floor = acceptance_time(workflow, now)

    context
    |> Runtime.caller_context()
    |> Map.put(:__jido_exec_max_concurrency__, max_concurrency)
    |> Runtime.wait_context(execution_id, fn -> max(now, floor) end)
  end

  @doc false
  @spec accept_wait_input(Workflow.t(), Wait.input(), non_neg_integer()) :: {:ok, Workflow.t()} | {:error, term()}
  def accept_wait_input(workflow, input, now) do
    with :ok <- Wait.validate_input(input, now) do
      receipts = wait_inputs(workflow)

      case Enum.find(receipts, &(&1.input.id == input.id)) do
        %{input: ^input} -> {:ok, workflow}
        %{} -> wait_error(:conflicting_input_id)
        nil -> accept_new_wait_input(workflow, input, now, receipts)
      end
    end
  end

  @doc false
  @spec resolve_wait_inputs(Workflow.t() | nil, term()) :: {:ok, Workflow.t() | nil} | {:error, term()}
  def resolve_wait_inputs(nil, _now), do: {:ok, nil}

  def resolve_wait_inputs(workflow, now) when is_integer(now) and now >= 0 do
    if halted?(workflow), do: {:ok, workflow}, else: resolve_open_wait_inputs(workflow, now)
  end

  def resolve_wait_inputs(_workflow, _now), do: wait_error(:invalid_clock)

  defp resolve_open_wait_inputs(workflow, now) do
    receipts = wait_inputs(workflow)
    now = acceptance_time(workflow, now)

    Enum.reduce_while(Runtime.pending_waits(workflow), {:ok, workflow}, fn request, {:ok, current} ->
      candidates = Enum.filter(receipts, &(&1.input.wait_id == request.id))

      case Runtime.resolve_wait(current, request.id, candidates, now) do
        {:error, _reason} = error -> {:halt, error}
        result -> {:cont, result}
      end
    end)
  end

  @doc false
  @spec validate_execution_options(keyword()) :: :ok | {:error, Exception.t()}
  def validate_execution_options(opts) do
    case Runtime.execution_options(opts, durable_policy_defaults()) do
      {:ok, _policy, _max_concurrency} -> :ok
      {:error, error} -> option_error(Exception.message(error), opts)
    end
  end

  @doc false
  @spec execution_policy(keyword()) :: map()
  def execution_policy(opts) do
    {:ok, policy} = Runtime.execution_policy(opts, durable_policy_defaults())
    policy
  end

  defp durable_policy_defaults,
    do: [base_delay_ms: 500, max_delay_ms: 30_000, max_concurrency: 1]

  # Without an order, Runic can prepare a binding before its sibling
  # joins. A ready Action then forces each of those joins to save alone.
  # Ordering prepares all candidates, so keep prepare_one on large graphs.
  defp order_joins(options, workflow, notify_join)
       when is_function(notify_join, 0) and map_size(workflow.graph.vertices) <= @max_ordered_vertices do
    if Enum.any?(workflow.graph.vertices, fn {_, node} -> is_struct(node, Workflow.Join) end) do
      Keyword.put(options, :runnable_order, &join_priority/1)
    else
      options
    end
  end

  defp order_joins(options, _workflow, _notify_join), do: options

  defp join_priority(%Runnable{node: %Workflow.Join{}}), do: 0
  defp join_priority(_), do: 1

  defp notifying_hooks(hooks, notify, notify_join, notify_component) do
    user_complete = hooks[:on_complete]
    user_failed = hooks[:on_failed]
    user_idle = hooks[:on_idle]

    hooks
    |> Keyword.put(:on_complete, fn runnable, result, state ->
      if user_complete, do: user_complete.(runnable, result, state)

      cond do
        notify_component && authored?(runnable.node) -> notify_component.()
        notify_join && defer_join?(runnable, state) -> notify_join.()
        true -> notify.()
      end
    end)
    |> Keyword.put(:on_failed, fn runnable, error, state ->
      if user_failed, do: user_failed.(runnable, error, state)
      notify.()
    end)
    |> Keyword.put(:on_idle, fn state ->
      if user_idle, do: user_idle.(state)
      notify.()
    end)
  end

  # Runic invokes on_complete before it applies the arrival. Check both
  # the current candidates and every node the join can activate. The
  # scheduler may choose any of them, including an independent branch.
  defp defer_join?(
         %Runnable{status: :completed, node: %Workflow.Join{} = join},
         %{dispatch_mode: :manual, admission_causes: [], workflow: workflow}
       ) do
    # Bound the scan on wide Flows. An incomplete view cannot prove safety.
    pending = Enum.take(Workflow.activation_descriptors(workflow), @max_routing_candidates + 1)

    length(pending) <= @max_routing_candidates and
      workflow.before_hooks == %{} and workflow.after_hooks == %{} and
      Enum.all?(Workflow.next_steps(workflow, join), &routing?/1) and
      Enum.all?(pending, &routing?(workflow.graph.vertices[&1.node_hash]))
  end

  defp defer_join?(_, _), do: false

  defp routing?(node), do: is_struct(node, Workflow.Join) or is_struct(node, Workflow.InputBinding)

  defp register_workflow(instance, id, persistence, owner, now, nil) do
    with :ok <- ContinuationStore.register(instance, id, persistence, owner) do
      ContinuationStore.update_workflow(instance, id, &resolve_wait_inputs(&1, now))
    end
  end

  defp register_workflow(instance, id, _persistence, owner, _now, entry) do
    with :ok <- ContinuationStore.register_new(instance, id, owner, entry), do: {:ok, nil}
  end

  defp resume_or_start_execution(runner, id, {workflow, nil, entry}, instruction, options, on_started)
       when not is_nil(entry) do
    start_worker(runner, id, workflow, instruction, options, on_started)
  end

  defp resume_or_start_execution(runner, id, {workflow, saved, nil}, instruction, options, on_started) do
    case resume_worker(runner, id, options) do
      {:error, :not_found} ->
        start_worker(runner, id, workflow, instruction, options, on_started)

      {:ok, worker} = resumed ->
        if awaiting_initial_input?(id, saved), do: admit_input(runner, id, worker, instruction, options), else: resumed

      error ->
        error
    end
  end

  defp start_worker(runner, id, workflow, instruction, options, on_started) do
    with {:ok, worker} <- Runner.start_workflow(runner, id, Workflow.enable_event_emission(workflow), options),
         :ok <- on_started.(worker) do
      admit_input(runner, id, worker, instruction, options)
    end
  end

  defp resume_worker(runner, id, options) do
    case Runner.resume(runner, id, options) do
      {:error, {:unsupported_batch_rehydration, :hybrid}} ->
        Runner.resume(runner, id, Keyword.put(options, :rehydration, :full))

      result ->
        result
    end
  end

  # Runic commits the graph before admitting the direct execution's input.
  # A recovered input can be a reference even before a runnable has started.
  defp awaiting_initial_input?(
         {:jido_execution, _, :durable, :flow, _},
         %Workflow{build_log: [_ | _], runnable_events: []} = saved
       ) do
    not Enum.any?(saved.graph.vertices, fn {_, vertex} ->
      match?(%Fact{}, vertex) or match?(%Workflow.FactRef{}, vertex)
    end)
  end

  defp awaiting_initial_input?(_id, _saved), do: false

  defp admit_input(runner, id, worker, instruction, options) do
    with {:ok, _} <-
           Runner.start_execution(
             runner,
             id,
             Jido.Exec.Fact.local_value(execution_input(instruction)),
             run_context: options[:run_context],
             scheduler_policies: options[:scheduler_policies]
           ),
         :ok <- checkpoint(runner, id) do
      {:ok, worker}
    end
  end

  defp execution_input(%Jido.Instruction{params: params}), do: params

  defp waiting(workflow),
    do: {:waiting, Runtime.pending_waits(workflow), Runtime.next_wait_deadline(workflow)}

  defp accept_new_wait_input(workflow, input, now, receipts) do
    request = Enum.find(Runtime.pending_waits(workflow), &(&1.id == input.wait_id))

    cond do
      halted?(workflow) ->
        wait_error(:not_waiting)

      is_nil(request) ->
        wait_error(:stale_target)

      not Wait.matches?(request, input.event, input.payload) ->
        wait_error(:unmatched_input)

      length(receipts) >= @wait_input_limit ->
        wait_error(:input_limit)

      true ->
        {:ok,
         record_wait_input(workflow, %{
           type: :jido_wait_input,
           input: input,
           accepted_at: acceptance_time(workflow, now),
           order: length(receipts)
         })}
    end
  end

  # Wall-clock correction must not reorder saved acceptance. Receipt order
  # breaks ties when UTC time moves backwards or remains unchanged.
  defp acceptance_time(nil, now), do: now

  defp acceptance_time(workflow, now) do
    accepted = Enum.reduce(wait_inputs(workflow), now, &max(&1.accepted_at, &2))
    Enum.reduce(Runtime.pending_waits(workflow), accepted, &max(&1.opened_at, &2))
  end

  defp wait_inputs(workflow) do
    for %Fact{meta: %{jido_wait_record: true}, value: %{type: :jido_wait_input} = value} <-
          Workflow.facts(workflow),
        do: value
  end

  # Host receipts share the Runic log. The next conditional checkpoint saves
  # host acceptance and Flow progress through the same durable event stream.
  defp record_wait_input(workflow, value) do
    root =
      Enum.find_value(workflow.graph.vertices, fn
        {id, %Workflow.Root{}} -> id
        _ -> nil
      end)

    fact =
      Fact.new(
        value: Map.put(value, :version, 1),
        meta: %{jido_wait_record: true},
        ancestry: {root, nil}
      )

    runnable =
      root
      |> Runnable.new(Workflow.root(), fact, %CausalContext{})
      |> Runnable.complete(nil, [FactProduced.new(fact, producer_label: :state_produced)])

    Workflow.apply_runnable(workflow, runnable)
  end

  defp validate_now(now) when is_integer(now) and now >= 0, do: :ok
  defp validate_now(_now), do: wait_error(:invalid_clock)
  defp now, do: System.system_time(:millisecond)

  defp option_error(message, opts) do
    {:error,
     Jido.Error.validation_error(message,
       kind: :config,
       subject: Jido.Durable,
       details: %{exec_opts: opts}
     )}
  end

  defp wait_error(reason),
    do: {:error, Jido.Error.config_error("wait host rejected operation", %{reason: reason})}
end
