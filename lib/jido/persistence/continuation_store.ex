defmodule Jido.Persistence.ContinuationStore do
  @moduledoc false
  @behaviour Runic.Runner.Store

  alias Jido.Persistence.Codec.Term
  alias Jido.Persistence.{Config, Store}
  alias __MODULE__.{BinaryDictionary, FactIndex, Native, Packed, Replay, SharedToolPayload, ToolPayload, ToolReceipt}
  alias Jido.Instance.RuntimeStore
  alias Runic.Workflow.Events.{FactProduced, JoinCompleted, JoinFactReceived}
  alias Runic.Workflow.{Fact, FactRef, FactResolver, RunnableCompleted, RunnableDispatched}

  @prefix "jido:execution:v3:"
  @fact_tag :jido_fact_value
  @fact_version 1
  @recent_facts 16

  @type execution_id ::
          {:jido_execution, String.t() | nil, String.t() | :durable | nil, String.t() | :flow, String.t()}
  @type profile :: Config.t() | Native.t()

  # Durable Flow Turns use the Agent persistence adapter. Ordinary Turns save
  # no graph.
  @impl true
  def init_store(opts), do: {:ok, Keyword.get(opts, :jido)}

  @impl true
  def for_workflow(id, jido), do: {id, jido}

  @impl true
  def save(_id, _log, _state), do: :ok

  @impl true
  def load(_id, _state), do: {:error, :not_found}

  @impl true
  def save_fact(hash, value, {{:jido_execution, _, _, _, _} = id, jido}) do
    with {:ok, _owner, %{config: profile}} <- registration(jido, id) do
      if match?(%Native{}, profile) or Packed.packed?(profile),
        do: Packed.stage_fact(id, hash, value),
        else: save_fact(id, hash, value, jido)
    end
  end

  def save_fact(hash, value, {id, jido}), do: save_fact(id, hash, value, jido)

  @impl true
  def load_fact(hash, {id, %Native{} = profile}), do: read_fact(profile, id, hash)
  def load_fact(hash, {id, %Config{} = profile}), do: read_fact(profile, id, hash)
  def load_fact(hash, {id, jido}), do: load_fact(id, hash, jido)

  @spec read_fact(profile(), execution_id(), term()) :: {:ok, term()} | {:error, term()}
  def read_fact(%Native{id: id} = scope, id, hash), do: Native.read_fact(scope, hash)
  def read_fact(%Config{} = profile, id, hash), do: load_fact_value(profile, id, hash)

  @spec claim(atom(), execution_id(), term(), term(), term()) ::
          {:new, profile(), map()} | :lookup | :aborted | {:error, term()}
  def claim(jido, id, %Config{execution_layout: :native} = config, _metadata, execution) do
    with_collection_lock(jido, id, fn ->
      case Native.insert(config, id, execution) do
        {:ok, scope} -> {:new, scope, %{config: Native.compact(scope)}}
        {:error, :conflict} -> :lookup
        error -> error
      end
    end)
  end

  def claim(
        jido,
        id,
        %Config{store: {Jido.Persistence.Ecto, _}, direct_execution_layout: :packed, codec: Term} = config,
        metadata,
        execution
      ) do
    packed = Packed.profile(config, fact_key(id, metadata))
    entry = registration_entry(packed, ToolPayload.new())
    save = fn -> save_fact_value(entry, id, metadata, execution, fact_digest(execution), nil) end

    with_collection_lock(jido, id, fn ->
      with :ok <- portable_fact(execution),
           {:ok, cursor} <- Packed.claim(packed, fact_index_key(id), save) do
        {:new, packed, Map.put(entry, :initial_cursor, cursor)}
      else
        {:error, :conflict} -> :lookup
        # A pre-existing separate execution may accept a larger input.
        {:error, {:rejected, :packed_checkpoint_too_large}} -> :lookup
        error -> error
      end
    end)
  end

  def claim(_, _, _, _, _), do: :lookup

  @spec direct_profile(Config.t(), execution_id(), term(), :read | :write) :: {:ok, profile()} | {:error, term()}
  def direct_profile(%Config{execution_layout: :native} = config, id, _metadata, access),
    do: Native.open(config, id, access)

  def direct_profile(%Config{store: {Jido.Persistence.Ecto, _opts}} = profile, id, metadata, access) do
    packed = Packed.profile(profile, fact_key(id, metadata))

    case Packed.detect(packed, access) do
      :empty when access == :write and profile.direct_execution_layout == :packed ->
        new_direct_profile(profile, packed, id)

      layout when layout in [:empty, :separate] ->
        {:ok, profile}

      result ->
        result
    end
  end

  def direct_profile(%Config{} = profile, _id, _metadata, _access), do: {:ok, profile}

  defp new_direct_profile(profile, packed, id) do
    # Separate cleanup removes metadata before the index. The index
    # reserves the ID until the interrupted deletion finishes.
    case Store.read(profile.store, fact_index_key(id)) do
      {:error, :not_found} -> {:ok, packed}
      {:ok, _index, _condition} -> {:ok, profile}
      error -> error
    end
  end

  @spec register(atom(), execution_id(), term(), pid()) :: :ok | :aborted | {:error, term()}
  def register(jido, id, config, owner \\ self())

  def register(jido, id, %Native{id: id} = scope, owner) do
    with_collection_lock(jido, id, fn -> register_native(jido, id, scope, owner) end)
  end

  def register(jido, id, config, owner) do
    with {:ok, %Config{} = profile} <- Config.open(config) do
      with_collection_lock(jido, id, fn -> register_execution(jido, id, profile, owner) end)
    end
  end

  @spec register_new(atom(), execution_id(), pid(), map()) :: :ok | :aborted | {:error, term()}
  def register_new(jido, id, owner, entry) do
    with_collection_lock(jido, id, fn -> RuntimeStore.put(jido, __MODULE__, id, {owner, entry}) end)
  end

  defp registration_entry(profile, catalogue),
    do: %{config: profile, catalogue: catalogue, facts: [], binary_sources: []}

  @spec release_registration(atom(), execution_id()) :: :ok | {:error, :not_running | :timeout}
  def release_registration(jido, id), do: RuntimeStore.delete_owned(jido, __MODULE__, id, self())

  defp register_native(jido, id, scope, owner) do
    # Accepting a Signal may already have advanced this operation's cursor.
    case RuntimeStore.fetch(jido, __MODULE__, id) do
      {:ok, {^owner, %{config: %Native{} = current}}} ->
        Native.same_run(current, scope)

      _ ->
        RuntimeStore.put(jido, __MODULE__, id, {owner, %{config: scope}})
    end
  end

  defp register_execution(jido, id, %Config{execution_layout: :native} = config, owner) do
    with {:ok, scope} <- Native.register(config, id), do: register_native(jido, id, scope, owner)
  end

  defp register_execution(jido, id, profile, owner) do
    case RuntimeStore.fetch(jido, __MODULE__, id) do
      {:ok, {^owner, %{config: ^profile}}} ->
        :ok

      _unregistered ->
        with {:ok, view} <- Packed.view(profile),
             {:ok, hashes} <- FactIndex.read(view, fact_index_key(id)),
             {:ok, catalogue} <- restore_tool_catalogue(view, id, hashes),
             {:ok, catalogue} <- restore_prepared_catalogue(view, id, catalogue) do
          entry = registration_entry(profile, catalogue)
          RuntimeStore.put(jido, __MODULE__, id, {owner, entry})
        end
    end
  end

  @spec tool_recorder(atom(), execution_id()) :: (term(), term(), (-> {map(), list()}) ->
                                                    {:ok, {map(), list()}} | {:error, term()})
  def tool_recorder(jido, id) do
    # The recorder can outlive its Worker in an asynchronous tool task.
    expected =
      case registration(jido, id) do
        {:ok, owner, %{config: %Native{cursor: %{run_id: run}}}} -> {owner, run}
        _ -> nil
      end

    fn slot, call, execute -> record_tool(jido, id, slot, fact_digest(call), execute, expected) end
  end

  defp record_tool(jido, id, slot, signature, execute, expected) do
    case registration(jido, id) do
      {:ok, owner, %{config: %Native{cursor: %{run_id: run}} = scope}} when {owner, run} == expected ->
        Native.tool(scope, slot, signature, execute)

      {:ok, _, %{config: %Native{}}} ->
        {:error, :execution_owner_replaced}

      {:ok, owner, %{config: profile}} ->
        record_binary_tool(jido, id, slot, signature, execute, owner, profile)

      error ->
        error
    end
  end

  defp record_binary_tool(jido, id, slot, signature, execute, owner, profile) do
    with {:ok, result, receipt, payloads} <- fetch_or_record_tool(profile, id, slot, signature, execute),
         :ok <- update_tool_catalogue(jido, id, owner, &ToolReceipt.add_payloads(receipt, &1, slot, payloads)) do
      {:ok, result}
    end
  end

  defp update_tool_catalogue(jido, id, owner, update) do
    update_registration(jido, id, owner, &Map.update!(&1, :catalogue, update))
  end

  defp update_registration(jido, id, owner, update) do
    case registration(jido, id) do
      {:ok, ^owner, current} ->
        next = update.(current)

        if next == current do
          :ok
        else
          replace_registration(jido, id, owner, current, next, update)
        end

      {:ok, _replaced, _entry} ->
        {:error, :execution_owner_replaced}

      error ->
        error
    end
  end

  defp replace_registration(jido, id, owner, current, next, update) do
    case RuntimeStore.compare_and_swap_owned(
           jido,
           __MODULE__,
           id,
           owner,
           current,
           next
         ) do
      {:error, :conflict} -> update_registration(jido, id, owner, update)
      result -> result
    end
  end

  defp fetch_or_record_tool(profile, id, slot, signature, execute) do
    case read_tool_receipt(profile, id, slot) do
      {:ok, receipt} -> ToolReceipt.result(profile, id, receipt, signature)
      {:error, :not_found} -> save_tool_receipt(profile, id, slot, signature, execute.())
      error -> error
    end
  end

  defp save_tool_receipt(profile, id, slot, signature, result) do
    Packed.receipt(profile, fn -> write_tool_receipt(profile, id, slot, signature, result) end)
  end

  defp write_tool_receipt(profile, id, slot, signature, result) do
    hash = tool_hash(slot)
    key = fact_key(id, hash)

    with {:ok, receipt, payloads} <- ToolReceipt.build(profile, signature, result),
         {:ok, bytes} <- encode_payload(profile, receipt),
         :ok <- record_fact_hash(profile, id, hash) do
      case Store.compare_and_swap(profile.store, key, :not_found, bytes) do
        :ok ->
          {:ok, result, receipt, payloads}

        {:error, :conflict} ->
          existing_tool_result(profile, id, slot, signature)

        error ->
          error
      end
    end
  end

  defp existing_tool_result(profile, id, slot, signature) do
    with {:ok, receipt} <- read_tool_receipt(profile, id, slot),
         do: ToolReceipt.result(profile, id, receipt, signature)
  end

  defp read_tool_receipt(profile, id, slot, opts \\ [trusted: true]),
    do: ToolReceipt.read(profile, fact_key(id, tool_hash(slot)), opts)

  defp restore_tool_catalogue(profile, id, hashes) do
    Enum.reduce_while(hashes, {:ok, ToolPayload.new()}, fn
      {:jido_tool_result, slot}, {:ok, catalogue} ->
        case read_tool_receipt(profile, id, slot) do
          {:ok, receipt} ->
            restore_tool_payloads(profile, id, receipt, catalogue, slot)

          {:error, :not_found} ->
            # The index is saved before its receipt. An interrupted save can leave an empty slot.
            {:cont, {:ok, catalogue}}

          {:error, _reason} = error ->
            {:halt, error}
        end

      _fact_hash, result ->
        {:cont, result}
    end)
  end

  defp restore_tool_payloads(profile, id, receipt, catalogue, slot) do
    case ToolReceipt.payloads(profile, id, receipt) do
      {:ok, payloads} -> {:cont, {:ok, ToolReceipt.add_payloads(receipt, catalogue, slot, payloads)}}
      {:error, _reason} = error -> {:halt, error}
    end
  end

  defp tool_hash(slot), do: {:jido_tool_result, slot}

  @spec prepare(atom(), execution_id(), map()) :: :ok | {:error, term()}
  def prepare(jido, id, value) do
    case registration(jido, id) do
      {:ok, owner, %{config: %Native{} = scope} = entry} ->
        with {:ok, next} <- Native.prepare(scope, value), do: advance_native(jido, id, owner, entry, next)

      {:ok, owner, entry} ->
        prepare_binary(jido, id, value, owner, entry)

      error ->
        error
    end
  end

  defp prepare_binary(jido, id, value, owner, %{config: config, catalogue: catalogue}) do
    record = {:jido_execution_prepared, 3, value}

    with {:ok, bytes} <- encode_referenced(config, record, ToolPayload.without_source(catalogue, :prepared)),
         :ok <- save_prepared(config, id, record, bytes) do
      payloads = prepared_payloads(config, value)
      update_tool_catalogue(jido, id, owner, &ToolPayload.add(&1, :prepared, payloads))
    end
  end

  defp save_prepared(config, id, record, bytes) do
    case Store.compare_and_swap(config.store, prepared_key(id), :not_found, bytes) do
      :ok -> :ok
      {:error, :conflict} -> accept_prepared(config, id, record)
      {:error, _reason} = error -> error
    end
  end

  defp restore_prepared_catalogue(%Config{codec: Term} = config, id, catalogue) do
    case read_prepared(config, id, trusted: true) do
      {:ok, {:jido_execution_prepared, 3, value}} ->
        {:ok, ToolPayload.add(catalogue, :prepared, prepared_payloads(config, value))}

      {:error, :not_found} ->
        {:ok, catalogue}

      {:error, _reason} = error ->
        error
    end
  end

  defp restore_prepared_catalogue(_config, _id, catalogue), do: {:ok, catalogue}

  defp prepared_payloads(%Config{codec: Term}, %{signal: %Jido.Signal{type: "jido.ai.request"}} = value) do
    payloads =
      [:signal, :admitted_signal]
      |> Enum.reduce(%{}, fn key, acc ->
        case Map.get(value, key) do
          %Jido.Signal{data: %{input: input}} -> ToolPayload.payloads(input, acc)
          %Jido.Signal{data: %{"input" => input}} -> ToolPayload.payloads(input, acc)
          _other -> acc
        end
      end)

    context = Map.get(value, :context, %{})

    context
    |> session_sources()
    |> Enum.reduce(payloads, &session_payloads/2)
  end

  defp prepared_payloads(_config, _value), do: %{}

  defp session_sources(%{agent_state: %{session: session}} = context),
    do: [session, Map.get(context, :jido_ai_session)]

  defp session_sources(context), do: [Map.get(context, :jido_ai_session)]

  defp session_payloads(value, payloads) do
    case Jido.Session.decode(value) do
      {:ok, session} -> Enum.reduce(session.thread.entries, payloads, &entry_payloads/2)
      {:error, _reason} -> payloads
    end
  end

  defp entry_payloads(%{kind: :ai_message, payload: %{"role" => role, "content" => content}}, payloads)
       when role in ["user", "assistant"],
       do: ToolPayload.payloads(content, payloads)

  defp entry_payloads(%{kind: :ai_message, payload: %{"role" => "tool"} = tool}, payloads),
    do: ToolPayload.payloads(tool, payloads)

  defp entry_payloads(%{kind: :ai_tool_attempt, payload: tool}, payloads), do: ToolPayload.payloads(tool, payloads)
  defp entry_payloads(_entry, payloads), do: payloads

  # Terminal checkpoint collection is best effort. A failed physical delete
  # must not change a Turn result which is already durable in the Agent record.
  @spec collect(atom(), execution_id(), (-> term())) :: :ok | {:error, term()}
  def collect(jido, id, on_collected \\ fn -> :ok end) do
    case RuntimeStore.fetch(jido, __MODULE__, id) do
      {:ok, {owner, %{config: config}}} when owner == self() ->
        schedule_collection(jido, id, owner, config, on_collected)

      {:ok, _registration} ->
        {:error, :execution_owner_replaced}

      _missing ->
        {:error, :execution_store_unavailable}
    end
  end

  defp schedule_collection(jido, id, owner, config, on_collected) do
    collect = fn ->
      with :ok <- collect_committed(jido, id, config), do: on_collected.()
    end

    with :ok <- RuntimeStore.delete_owned(jido, __MODULE__, id, owner),
         {:ok, _pid} <- Task.Supervisor.start_child(Jido.Instance.Names.task_supervisor(jido), collect),
         do: :ok
  end

  @spec collect_committed(atom(), execution_id(), profile()) :: :ok | :aborted | {:error, term()}
  def collect_committed(jido, id, %Native{id: id} = scope),
    do: collect_unowned(jido, id, fn -> Native.delete(scope) end)

  def collect_committed(jido, id, %Config{execution_layout: :native} = config),
    do: collect_unowned(jido, id, fn -> Native.collect(config, id) end)

  def collect_committed(jido, id, %Config{} = config) do
    collect_unowned(jido, id, fn -> delete_execution(config, id) end)
  end

  @spec delete_durable(atom(), execution_id(), profile(), (-> :ok | {:error, term()})) :: :ok | {:error, term()}
  def delete_durable(jido, {:jido_execution, _, :durable, :flow, _} = id, config, check) do
    case collect_unowned(jido, id, fn -> delete_terminal(config, id, check) end) do
      :aborted -> {:error, :execution_busy}
      {:error, :execution_owner_replaced} -> {:error, :execution_busy}
      result -> result
    end
  end

  defp delete_terminal(%Native{} = scope, _id, check) do
    with :ok <- check.(), do: Native.delete(scope)
  end

  defp delete_terminal(%Config{store: {Packed, opts}}, _id, check) do
    with :ok <- check.(), do: Packed.delete_execution(opts)
  end

  # Replace the index before deleting any data. Registration cannot read a
  # marked index. A retry needs neither the original metadata nor the graph.
  defp delete_terminal(config, id, check) do
    index = fact_index_key(id)

    with {:ok, bytes, condition} <- Store.read(config.store, index),
         {:ok, record} <- decode(config, bytes) do
      case record do
        {:jido_deleting, 1, count, facts} when is_integer(count) and count >= 0 ->
          delete_checkpoints(config, id, count, facts)

        facts ->
          mark_deleting(config, id, index, condition, facts, check)
      end
    end
  end

  defp mark_deleting(config, id, index, condition, facts, check) do
    with :ok <- FactIndex.check(facts),
         :ok <- check.(),
         {:ok, count, _} <- read_batch_count(config, id, :read),
         {:ok, marker} <- Config.encode(config, {:jido_deleting, 1, count, facts}),
         :ok <- Store.compare_and_swap(config.store, index, condition, marker),
         do: delete_checkpoints(config, id, count, facts)
  end

  defp collect_unowned(jido, id, collect) do
    with_collection_lock(
      jido,
      id,
      fn ->
        case RuntimeStore.fetch(jido, __MODULE__, id) do
          :error ->
            collect.()

          {:ok, {owner, _entry}} ->
            collect_if_dead(jido, id, owner, collect)

          error ->
            error
        end
      end,
      0
    )
  end

  defp collect_if_dead(jido, id, owner, collect) do
    if Process.alive?(owner) do
      {:error, :execution_owner_replaced}
    else
      with :ok <- RuntimeStore.delete_owned(jido, __MODULE__, id, owner),
           do: collect.()
    end
  end

  # A collector must finish before another owner can register the same execution.
  defp with_collection_lock(jido, id, fun, retries \\ :infinity),
    do: :global.trans({{__MODULE__, jido, id}, self()}, fun, [node()], retries)

  @impl true
  def append({:jido_execution, _, _, _, _} = id, events, {id, jido}) do
    facts = Packed.take_facts(id)

    case registration(jido, id) do
      {:ok, owner, %{config: %Native{}} = entry} ->
        runner = Jido.Instance.Names.exec_runner(jido)

        if Runic.Runner.lookup(runner, id) == self(),
          do: append_native(jido, id, owner, entry, events, facts, :worker),
          else: {:error, :execution_owner_replaced}

      {:ok, _, _} ->
        append_binary(jido, id, events, facts)

      error ->
        error
    end
  end

  def append(id, events, {id, jido}), do: append(id, events, jido)

  def append({:jido_execution, _, _, _, _} = id, events, jido) when is_list(events) do
    with {:ok, events} <- detach_join_values(events, id, jido),
         {:ok, _owner, %{config: config, catalogue: catalogue, facts: facts}} <- registration(jido, id),
         {:ok, events} <- detach_dispatch_values(events, config, id, facts),
         {:ok, batch_count, condition} <- read_batch_count(config, id) do
      append_batch(config, id, batch_count, condition, detach_completion_values(events), catalogue)
    end
  end

  # Non-durable Turns share the Runner Store but do not persist execution events.
  def append(_id, _events, _jido), do: {:ok, 0}

  defp append_native(jido, id, owner, entry, events, facts, source) do
    with {:ok, next} <- Native.append(entry.config, events, facts, source),
         :ok <- advance_native(jido, id, owner, entry, next),
         do: {:ok, next.cursor.revision}
  end

  defp advance_native(jido, id, owner, entry, next),
    do: RuntimeStore.compare_and_swap_owned(jido, __MODULE__, id, owner, entry, %{entry | config: Native.compact(next)})

  defp append_binary(jido, {:jido_execution, _, :durable, :flow, _} = id, events, facts) do
    with {:ok, profile} <- worker_profile(jido, id) do
      case checkpoint(profile, id, jido, facts, events) do
        {:error, {:rejected, :packed_checkpoint_too_large}} = error ->
          split_binding(profile, id, jido, facts, events, error)

        result ->
          result
      end
    end
  end

  defp append_binary(jido, id, events, _facts), do: append(id, events, jido)

  # Hand the initial cursor to this execution's Worker once. A replacement
  # owner or a restarted Worker must reconstruct its view from the database.
  defp worker_profile(jido, id) do
    case registration(jido, id) do
      {:ok, owner, %{initial_cursor: cursor, config: profile} = entry} ->
        runner = Jido.Instance.Names.exec_runner(jido)
        next = Map.delete(entry, :initial_cursor)

        with true <- Runic.Runner.lookup(runner, id) == self(),
             :ok <- RuntimeStore.compare_and_swap_owned(jido, __MODULE__, id, owner, entry, next),
             :ok <- Packed.seed(profile, cursor) do
          {:ok, profile}
        else
          false -> {:error, :execution_owner_replaced}
          error -> error
        end

      {:ok, _, entry} ->
        {:ok, entry.config}

      error ->
        error
    end
  end

  defp checkpoint(profile, id, jido, facts, events) do
    Packed.checkpoint(profile, fn ->
      with :ok <- save_checkpoint_facts(id, facts, jido), do: append(id, events, jido)
    end)
  end

  # A size rejection happens before SQL. Joins carry their values in
  # JoinCompleted. Only the binding produces a staged fact. Keep the same
  # worker and predecessor token, and stop at the first unconfirmed write.
  defp split_binding(profile, id, jido, [{hash, _}] = facts, [%JoinFactReceived{} | _] = events, error) do
    {joins, binding} = Enum.split_while(events, &(not is_struct(&1, FactProduced)))

    case {List.last(joins), binding} do
      {%RunnableCompleted{}, [%FactProduced{hash: ^hash, meta: %{runic: %{input_bindings: _}}} | _]} ->
        with {:ok, _} <- checkpoint(profile, id, jido, [], joins) do
          checkpoint(profile, id, jido, facts, binding)
        end

      _ ->
        error
    end
  end

  defp split_binding(_profile, _id, _jido, _facts, _events, error), do: error

  defp save_checkpoint_facts(id, facts, jido) do
    Enum.reduce_while(facts, :ok, fn {hash, value}, :ok ->
      case save_fact(id, hash, value, jido) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  @impl true
  # Runic needs the concrete inputs of unfinished dispatches. Its graph
  # rehydration resolves the live frontier separately. Keep cold lifecycle
  # values as references on this internal path only.
  def stream({:jido_execution, _, _, _, _} = id, {id, jido}), do: stream_events(id, jido, :recovery)
  def stream({:jido_execution, _, _, _, _} = id, jido), do: stream_events(id, jido, :full)
  def stream(_id, _jido), do: {:error, :not_found}

  defp stream_events(id, jido, purpose) do
    case config(jido, id) do
      {:ok, %Native{} = scope} ->
        with {:ok, events} <- Native.stream(scope) do
          Replay.restore_lifecycle_values(events, FactResolver.new({__MODULE__, {id, scope}}), purpose)
        end

      {:ok, config} ->
        stream_binary(config, id, purpose)

      error ->
        error
    end
  end

  defp stream_binary(config, id, purpose) do
    with {:ok, view} <- Packed.view(config),
         {:ok, events} <- read_events(view, id, read_mode(config)) do
      Replay.restore_lifecycle_values(events, FactResolver.new({__MODULE__, {id, view}}), purpose)
    end
  end

  defp read_events(config, id, mode) do
    with {:ok, revision, _condition} <- read_batch_count(config, id, mode),
         do: events_at(config, id, revision)
  end

  defp events_at(config, id, batch_count) do
    with true <- batch_count > 0,
         {:ok, batches} <- read_batches(config, id, 1, batch_count, []) do
      batches
      |> Enum.reverse()
      |> Enum.concat()
      |> Replay.reference_join_values()
    else
      false -> {:error, :not_found}
      error -> error
    end
  end

  @spec save_fact(term(), term(), term(), atom()) :: :ok | {:error, term()}
  def save_fact({:jido_execution, _, _, _, _} = id, hash, value, jido),
    do: save_fact(id, hash, value, jido, nil)

  def save_fact(_id, _hash, _value, _jido), do: :ok

  # Every fact value reaches storage here, before the batch that names it. A
  # rejected value fails that save, so the Flow cannot go on from it.
  defp save_fact(id, hash, value, jido, contributions) do
    with :ok <- portable_fact(value),
         {:ok, owner, entry} <- registration(jido, id),
         digest = fact_digest(value),
         {:ok, sources} <-
           Packed.transaction(entry.config, fn -> save_fact_value(entry, id, hash, value, digest, contributions) end) do
      # A nested packed write may still roll back. Only cache committed digests.
      if Packed.packed?(entry.config) do
        :ok
      else
        register_fact(jido, id, owner, hash, digest, sources)
      end
    end
  end

  defp register_fact(jido, id, owner, hash, digest, sources) do
    update_registration(jido, id, owner, fn current ->
      known = Enum.take(sources ++ current.binary_sources, @recent_facts)
      %{current | facts: remember(current.facts, hash, digest), binary_sources: known}
    end)
  end

  # RuntimeStore copies the registration on each read and conditional write.
  # Keep the first input and a small window of recent digests. Older references
  # can be verified against the immutable value, including after a restart.
  defp remember([], hash, digest), do: [{hash, digest}]

  defp remember([first | recent] = facts, hash, digest) do
    if {hash, digest} in facts do
      facts
    else
      [first, {hash, digest} | Enum.take(recent, @recent_facts - 1)]
    end
  end

  defp portable_fact(value) do
    if Jido.Codec.Term.valid?(value), do: :ok, else: {:error, :non_portable_flow_output}
  end

  @spec load_fact(term(), term(), atom()) :: {:ok, term()} | {:error, term()}
  def load_fact({:jido_execution, _, _, _, _} = id, hash, jido) do
    with {:ok, config} <- config(jido, id), do: read_fact(config, id, hash)
  end

  def load_fact(_id, _hash, _jido), do: {:error, :not_found}

  defp detach_join_values(events, id, jido) do
    Enum.reduce_while(events, {:ok, []}, fn
      %JoinCompleted{} = event, {:ok, detached} ->
        case save_fact(id, event.result_fact_hash, event.result_value, jido, event.contribution_fact_hashes) do
          :ok -> {:cont, {:ok, [%{event | result_value: nil} | detached]}}
          {:error, _reason} = error -> {:halt, error}
        end

      event, {:ok, detached} ->
        {:cont, {:ok, [event | detached]}}
    end)
    |> case do
      {:ok, detached} -> {:ok, Enum.reverse(detached)}
      {:error, _reason} = error -> error
    end
  end

  defp detach_dispatch_values(events, config, id, facts) do
    events
    |> Enum.reduce_while([], fn
      %RunnableDispatched{input_fact: %Fact{hash: hash, value: value} = fact} = event, detached ->
        case confirmed_fact?(facts, config, id, hash, value) do
          {:ok, true} -> {:cont, [%{event | input_fact: fact_ref(fact)} | detached]}
          {:ok, false} -> {:cont, [event | detached]}
          {:error, _reason} = error -> {:halt, error}
        end

      event, detached ->
        {:cont, [event | detached]}
    end)
    |> case do
      {:error, _reason} = error -> error
      detached -> {:ok, Enum.reverse(detached)}
    end
  end

  # An index entry is reserved before its value is written. After a restart,
  # check the row itself before using the index entry as a reference source.
  defp confirmed_fact?([{hash, digest} | _], _config, _id, hash, value),
    do: {:ok, fact_digest(value) == digest}

  defp confirmed_fact?([_ | rest], config, id, hash, value),
    do: confirmed_fact?(rest, config, id, hash, value)

  defp confirmed_fact?([], config, id, hash, value) do
    case load_fact_value(config, id, hash) do
      {:ok, stored} -> {:ok, stored === value}
      {:error, :not_found} -> {:ok, false}
      error -> error
    end
  end

  defp fact_ref(fact), do: struct!(FactRef, Map.drop(Map.from_struct(fact), [:value]))

  # Runic persists FactProduced values before it appends a batch with their
  # values cleared. A matching completion can use the same saved value.
  defp detach_completion_values(events) do
    saved =
      for %FactProduced{value: nil, hash: hash, payload_digest: %Runic.Identity{} = digest} <- events,
          into: MapSet.new(),
          do: {hash, digest}

    Enum.map(events, fn
      %RunnableCompleted{result_fact: %Fact{} = fact} = event ->
        if MapSet.member?(saved, {fact.hash, fact.payload_digest}) do
          %{event | result_fact: fact_ref(fact)}
        else
          event
        end

      event ->
        event
    end)
  end

  # Read the revision and the graph from the same committed prefix. An
  # incompatible execution needs only the head, with no graph rehydration.
  @spec read_checkpoint(profile(), execution_id(), :metadata | :workflow) ::
          {:ok, non_neg_integer(), Runic.Workflow.t() | nil} | {:error, term()}
  def read_checkpoint(%Native{id: id, access: :read} = scope, id, mode) do
    project_snapshot(scope.cursor.revision, mode, fn -> Native.read_workflow(scope) end)
  end

  def read_checkpoint(%Config{} = profile, id, mode) do
    with {:ok, view} <- Packed.view(profile),
         {:ok, revision, _} <- read_batch_count(view, id, :read) do
      project_snapshot(revision, mode, fn -> workflow_at(view, id, revision) end)
    end
  end

  defp workflow_at(view, id, revision) do
    with {:ok, events} <- events_at(view, id, revision), do: Replay.workflow(events, id, view)
  end

  defp project_snapshot(revision, :metadata, _load), do: {:ok, revision, nil}

  defp project_snapshot(revision, :workflow, load) do
    with {:ok, workflow} <- load.(), do: {:ok, revision, workflow}
  end

  @spec read_workflow(profile(), execution_id()) :: {:ok, Runic.Workflow.t()} | {:error, term()}
  def read_workflow(%Native{id: id} = scope, id), do: Native.read_workflow(scope)

  def read_workflow(%Config{} = profile, id) do
    with {:ok, view} <- Packed.view(profile), do: load_workflow(view, id, :read)
  end

  defp read_mode(config), do: if(Packed.packed?(config), do: :read, else: :repair)

  @spec update_workflow(atom(), execution_id(), (Runic.Workflow.t() -> {:ok, Runic.Workflow.t()} | {atom(), term()})) ::
          {:ok, Runic.Workflow.t() | nil} | {atom(), term()}
  def update_workflow(jido, id, transition) do
    case registration(jido, id) do
      {:ok, owner, %{config: %Native{} = scope} = entry} ->
        update_native(jido, id, owner, entry, Native.view(scope), transition)

      {:ok, _, %{config: profile}} ->
        update_binary(jido, id, profile, transition)

      error ->
        error
    end
  end

  defp update_native(_, _, _, _, {:error, :not_found}, _), do: {:ok, nil}
  defp update_native(_, _, _, _, {:error, _} = error, _), do: error

  defp update_native(jido, id, owner, entry, {:ok, %{workflow: workflow} = view}, transition) do
    case transition.(workflow) do
      {:ok, ^workflow} ->
        {:ok, workflow}

      {:ok, next} ->
        events = Enum.reverse(next.uncommitted_events)

        with {:ok, _} <- append_native(jido, id, owner, entry, events, [], {:host, view}),
             do: {:ok, %{next | uncommitted_events: []}}

      error ->
        error
    end
  end

  defp update_binary(jido, id, profile, transition) do
    with {:ok, view} <- Packed.view(profile),
         {:ok, workflow} <- load_workflow(view, id, read_mode(profile)) do
      case transition.(workflow) do
        {:ok, ^workflow} ->
          {:ok, workflow}

        {:ok, next} ->
          persist_transition(profile, id, jido, next)

        error ->
          error
      end
    else
      {:error, :not_found} -> {:ok, nil}
      error -> error
    end
  end

  defp persist_transition(profile, id, jido, next) do
    events = Enum.reverse(next.uncommitted_events)

    with {:ok, _batch_count} <- Packed.transaction(profile, fn -> persist_events(id, events, jido) end) do
      {:ok, %{next | uncommitted_events: []}}
    end
  end

  defp load_workflow(profile, id, mode) do
    with {:ok, events} <- read_events(profile, id, mode),
         do: Replay.workflow(events, id, profile)
  end

  defp persist_events(id, events, jido) do
    with :ok <- persist_event_facts(events, id, jido) do
      append(id, strip_event_fact_values(events), jido)
    end
  end

  defp persist_event_facts(events, id, jido) do
    Enum.reduce_while(events, :ok, fn
      %FactProduced{} = event, :ok ->
        case save_fact(id, event.hash, event.value, jido) do
          :ok -> {:cont, :ok}
          {:error, _reason} = error -> {:halt, error}
        end

      _event, :ok ->
        {:cont, :ok}
    end)
  end

  defp strip_event_fact_values(events) do
    Enum.map(events, fn
      %FactProduced{} = event -> %{event | value: nil}
      event -> event
    end)
  end

  defp config(jido, id) do
    with {:ok, _owner, %{config: config}} <- registration(jido, id), do: {:ok, config}
  end

  defp registration(jido, id) do
    case RuntimeStore.fetch(jido, __MODULE__, id) do
      {:ok, {owner, entry}} ->
        if Process.alive?(owner), do: {:ok, owner, entry}, else: {:error, :execution_owner_lost}

      _ ->
        {:error, :execution_store_unavailable}
    end
  end

  defp append_batch(_config, _id, batch_count, _condition, [], _catalogue), do: {:ok, batch_count}

  defp append_batch(config, id, batch_count, condition, events, catalogue) do
    next = batch_count + 1

    # The first batch commits the graph, even if the count write fails.
    # Readers that expect effect bindings must reject a metadata-based graph.
    batch = if next == 1, do: {:jido_execution_batch, 2, events}, else: events

    with {:ok, bytes} <- encode_batch(config, batch, catalogue),
         :ok <-
           Store.compare_and_swap(
             config.store,
             batch_key(id, next),
             :not_found,
             bytes
           ),
         :ok <- write_batch_count(config, id, condition, next) do
      {:ok, next}
    end
  end

  defp save_fact_value(%{config: config, facts: facts} = entry, id, hash, value, digest, contributions) do
    case Store.read(config.store, fact_key(id, hash)) do
      {:ok, _bytes, _condition} ->
        accept_existing_fact(config, id, hash, value)

      {:error, :not_found} ->
        with {:ok, format, contents} <- fact_contents(contributions, value, hash, config, id, facts),
             :ok <- record_fact_hash(config, id, hash),
             {catalogue, sources} = binary_sources(entry, format, hash, contents),
             record = {@fact_tag, @fact_version, 0, digest, format, contents},
             {:ok, bytes} <- encode_fact(config, record, catalogue) do
          insert_fact(config, id, hash, value, bytes, sources)
        end

      error ->
        error
    end
  end

  defp insert_fact(config, id, hash, value, bytes, sources) do
    case Store.compare_and_swap(
           config.store,
           fact_key(id, hash),
           :not_found,
           bytes
         ) do
      :ok -> {:ok, sources}
      {:error, :conflict} -> accept_existing_fact(config, id, hash, value)
      error -> error
    end
  end

  # Only an independent, committed fact can supply binary data. The cache
  # stores digests and occurrence keys, never binary contents. Sources are
  # limited to one hop so that corrupt references cannot cause a cycle.
  defp binary_sources(%{config: %Config{codec: Term}, catalogue: {_, nil}} = entry, :full, hash, value) do
    if not Packed.packed?(entry.config) and :erlang.external_size(value) > 65_536 do
      large_binary_sources(entry, hash, value)
    else
      {entry.catalogue, []}
    end
  end

  defp binary_sources(entry, _format, _hash, _value), do: {entry.catalogue, []}

  defp large_binary_sources(entry, hash, value) do
    all = ToolPayload.payloads(value)
    payloads = Map.filter(all, fn {_digest, bytes} -> byte_size(bytes) > 65_536 end)
    known = Map.new(entry.binary_sources)
    matches = Map.take(payloads, Map.keys(known))

    if map_size(matches) == 0 do
      sources = payloads |> Map.keys() |> Enum.take(@recent_facts) |> Enum.map(&{&1, hash})
      catalogue = if entry.config.execution_compression, do: entry.catalogue, else: {:independent, Map.values(all)}
      {catalogue, sources}
    else
      refs = Map.new(matches, fn {digest, bytes} -> {bytes, {{:fact, Map.fetch!(known, digest)}, digest}} end)
      {{:fact_sources, refs}, []}
    end
  end

  # A Join result is the ordered list of its input values. Use a recipe only
  # when every input already has an exact, smaller reference in this execution.
  defp fact_contents([_ | _] = hashes, value, hash, config, id, facts) do
    if :erlang.external_size(hashes) < :erlang.external_size(value) do
      case confirmed_contributions?(hashes, value, hash, config, id, facts) do
        {:ok, true} -> {:ok, :join, hashes}
        {:ok, false} -> {:ok, :full, value}
        error -> error
      end
    else
      {:ok, :full, value}
    end
  end

  defp fact_contents(_contributions, value, _hash, _config, _id, _facts), do: {:ok, :full, value}

  defp confirmed_contributions?([input | hashes], [value | values], hash, config, id, facts) when input !== hash do
    case confirmed_fact?(facts, config, id, input, value) do
      {:ok, true} -> confirmed_contributions?(hashes, values, hash, config, id, facts)
      other -> other
    end
  end

  defp confirmed_contributions?([], [], _hash, _config, _id, _facts), do: {:ok, true}
  defp confirmed_contributions?(_hashes, _values, _hash, _config, _id, _facts), do: {:ok, false}

  defp accept_existing_fact(config, id, hash, value) do
    with {:ok, stored} <- load_fact_value(config, id, hash),
         true <- stored === value do
      # Its index entry was reserved before the fact was made visible.
      # Replaying an older page must not append that entry again.
      {:ok, []}
    else
      false -> {:error, :fact_value_conflict}
      error -> error
    end
  end

  defp load_fact_value(config, id, hash) do
    with {:ok, value, _known} <- resolve_fact(config, id, fact_key(id, hash), %{}, trusted: true),
         do: {:ok, value}
  end

  # Cache resolved values for one reconstruction. The in-progress entry
  # rejects cycles and distinguishes them from a valid nil contribution.
  defp resolve_fact(config, id, key, known, opts) do
    case Map.fetch(known, key) do
      {:ok, :loading} ->
        {:error, :invalid_execution_checkpoint}

      {:ok, {:loaded, value}} ->
        {:ok, value, known}

      :error ->
        with {:ok, bytes, _condition} <- Store.read(config.store, key),
             {:ok, record} <- decode_referenced(config, id, bytes, opts) do
          resolve_fact_record(record, config, id, key, known, opts)
        end
    end
  end

  defp resolve_fact_record({@fact_tag, @fact_version, 0, digest, format, contents}, config, id, key, known, opts)
       when is_binary(digest) and byte_size(digest) == 32 do
    loading = Map.put(known, key, :loading)

    with {:ok, value, known} <- resolve_fact_contents(format, contents, config, id, loading, opts),
         :ok <- verify_fact_digest(value, digest) do
      {:ok, value, Map.put(known, key, {:loaded, value})}
    end
  end

  defp resolve_fact_record(_record, _config, _id, _key, _known, _opts), do: {:error, :invalid_execution_checkpoint}

  defp resolve_fact_contents(:full, value, _config, _id, known, _opts), do: {:ok, value, known}

  defp resolve_fact_contents(:join, [_ | _] = hashes, config, id, known, opts) do
    if List.improper?(hashes) do
      {:error, :invalid_execution_checkpoint}
    else
      resolve_contributions(hashes, config, id, known, opts)
    end
  end

  defp resolve_fact_contents(_format, _contents, _config, _id, _known, _opts),
    do: {:error, :invalid_execution_checkpoint}

  defp resolve_contributions(hashes, config, id, known, opts) do
    hashes
    |> Enum.reduce_while({:ok, [], known}, fn hash, {:ok, values, seen} ->
      case resolve_fact(config, id, fact_key(id, hash), seen, opts) do
        {:ok, value, seen} -> {:cont, {:ok, [value | values], seen}}
        {:error, _reason} -> {:halt, {:error, :invalid_execution_checkpoint}}
      end
    end)
    |> case do
      {:ok, values, seen} -> {:ok, Enum.reverse(values), seen}
      error -> error
    end
  end

  defp accept_prepared(config, id, expected) do
    with {:ok, actual} <- read_prepared(config, id, trusted: true) do
      if actual == expected, do: :ok, else: {:error, :execution_prepare_conflict}
    end
  end

  defp read_prepared(config, id, opts) do
    with {:ok, bytes, _condition} <- Store.read(config.store, prepared_key(id)) do
      # A preparation can reference shared tool payloads. It cannot reference itself.
      with {:ok, encoded} <- Config.decode(config, bytes, opts),
           {:ok, {:jido_execution_prepared, 3, value} = record} <-
             expand_payloads(config, id, encoded, Keyword.put(opts, :allow_prepared, false)),
           true <- is_map(value) do
        {:ok, record}
      else
        _invalid -> {:error, :invalid_execution_checkpoint}
      end
    end
  end

  defp record_fact_hash(config, id, hash), do: FactIndex.add(config, fact_index_key(id), hash)

  defp read_batch_count(config, id, mode \\ :repair) do
    case Store.read(config.store, key(id)) do
      {:ok, bytes, condition} ->
        case decode(config, bytes) do
          {:ok, batch_count} when is_integer(batch_count) and batch_count >= 0 ->
            recover_tail(config, id, batch_count, condition, mode)

          _invalid ->
            {:error, :invalid_execution_checkpoint}
        end

      {:error, :not_found} ->
        recover_tail(config, id, 0, :not_found, mode)

      error ->
        error
    end
  end

  # The batch is the commit. Read-only projections follow committed batches
  # beyond the count without repairing that count.
  defp recover_tail(config, id, batch_count, condition, mode) do
    next = batch_count + 1

    case Store.read(config.store, batch_key(id, next)) do
      {:ok, bytes, _chunk_condition} ->
        with {:ok, _events} <- decode_batch(config, id, bytes) do
          recover_batch(config, id, next, condition, mode)
        end

      {:error, :not_found} ->
        {:ok, batch_count, condition}

      error ->
        error
    end
  end

  defp recover_batch(config, id, next, condition, mode) do
    case mode do
      :read ->
        recover_tail(config, id, next, condition, mode)

      :repair ->
        with :ok <- write_batch_count(config, id, condition, next),
             do: read_batch_count(config, id, mode)
    end
  end

  defp read_batches(_config, _id, index, last, batches) when index > last,
    do: {:ok, batches}

  defp read_batches(config, id, index, last, batches) do
    with {:ok, bytes, _condition} <- Store.read(config.store, batch_key(id, index)),
         {:ok, events} <- decode_batch(config, id, bytes) do
      read_batches(config, id, index + 1, last, [events | batches])
    end
  end

  defp decode_batch(config, id, bytes) do
    case decode_referenced(config, id, bytes) do
      {:ok, record} -> batch_events(record)
      _invalid -> {:error, :invalid_execution_checkpoint}
    end
  end

  defp batch_events({:jido_execution_batch, 2, events}) when is_list(events), do: batch_events(events)

  defp batch_events([_ | _] = events) do
    if List.improper?(events), do: {:error, :invalid_execution_checkpoint}, else: {:ok, events}
  end

  defp batch_events(_invalid), do: {:error, :invalid_execution_checkpoint}

  defp write_batch_count(config, id, condition, batch_count) do
    with {:ok, bytes} <- Config.encode(config, batch_count) do
      Store.compare_and_swap(config.store, key(id), condition, bytes)
    end
  end

  defp encode_batch(%Config{codec: Term, execution_compression: false} = config, events, catalogue) do
    with {:ok, bytes} <- encode_referenced(config, events, catalogue) do
      BinaryDictionary.encode(bytes, BinaryDictionary.identity_patterns(events))
    end
  end

  defp encode_batch(config, events, catalogue), do: encode_referenced(config, events, catalogue)

  defp encode_fact(_config, {@fact_tag, _, _, _, :full, value} = record, {:independent, payloads}) do
    with {:ok, bytes} <- Term.encode(record), do: encode_dictionary(bytes, payloads, value)
  end

  defp encode_fact(config, record, {:fact_sources, refs}) do
    with {:ok, parts} <- Term.encode_segments(record) do
      segments = Enum.map(parts, &Map.get(refs, &1, &1))
      encode_payload(config, {:jido_tool_payload_refs, 1, segments})
    end
  end

  defp encode_fact(
         %Config{codec: Term, execution_compression: false} = config,
         {@fact_tag, @fact_version, 0, _digest, :full, value} = record,
         catalogue
       ) do
    with {:ok, bytes} <- encode_referenced(config, record, catalogue) do
      encode_dictionary(bytes, Map.values(ToolPayload.payloads(value)), value)
    end
  end

  defp encode_fact(config, record, catalogue), do: encode_referenced(config, record, catalogue)

  # A payload larger than half the record cannot repeat.
  defp encode_dictionary(bytes, [payload], value) when byte_size(payload) > div(byte_size(bytes), 2),
    do: BinaryDictionary.encode(bytes, BinaryDictionary.identity_patterns(value))

  defp encode_dictionary(bytes, payloads, value) do
    patterns = Enum.uniq(payloads ++ BinaryDictionary.identity_patterns(value))
    BinaryDictionary.encode(bytes, patterns)
  end

  defp encode_payload(%Config{codec: Term, execution_compression: true}, value),
    do: Term.encode_compact(value)

  defp encode_payload(config, value), do: Config.encode(config, value)

  defp encode_referenced(%Config{codec: Term} = config, value, {_refs, pattern} = catalogue)
       when not is_nil(pattern) do
    with {:ok, bytes} <- Config.encode(config, value) do
      case ToolPayload.pack(bytes, catalogue) do
        ^bytes when not config.execution_compression -> {:ok, bytes}
        ^bytes -> encode_payload(config, value)
        packed -> encode_payload(config, packed)
      end
    end
  end

  defp encode_referenced(config, value, _catalogue), do: encode_payload(config, value)

  @spec inspect_record(Config.t(), binary(), term()) :: {:ok, term()} | {:error, term()}
  def inspect_record(config, @prefix <> suffix, {:jido_execution_dictionary, 1, _, _} = record),
    do: inspect_referenced_record(config, suffix, record)

  def inspect_record(config, @prefix <> suffix, {:jido_tool_payload_refs, 1, _segments} = packed),
    do: inspect_referenced_record(config, suffix, packed)

  def inspect_record(config, @prefix <> suffix, {@fact_tag, @fact_version, 0, _, :join, _} = record),
    do: inspect_referenced_record(config, suffix, record)

  def inspect_record(config, key, {:jido_fact_index, _version, _entries} = record) do
    with {:ok, hashes} <- FactIndex.expand(config, key, record), do: {:ok, {:jido_fact_index, 1, hashes}}
  end

  def inspect_record(_config, _key, {:jido_execution_batch, _, _} = record), do: batch_events(record)

  def inspect_record(_config, _key, record), do: {:ok, record}

  defp inspect_referenced_record(config, suffix, record) do
    [encoded_id | record_key] = String.split(suffix, ":", parts: 2)

    with {:ok, bytes} <- Base.url_decode64(encoded_id, padding: false),
         {:ok, id} <- decode_identity(bytes),
         {:ok, record} <- expand_dictionary(config, record, []),
         {:ok, record} <- expand_payloads(config, id, record, allow_prepared: record_key != ["prepared"]) do
      inspect_expanded_record(config, id, @prefix <> suffix, record)
    else
      _invalid -> {:error, :invalid_execution_checkpoint}
    end
  end

  defp inspect_expanded_record(config, id, key, {@fact_tag, @fact_version, 0, digest, :join, _} = record) do
    with {:ok, value, _known} <- resolve_fact_record(record, config, id, key, %{}, []),
         do: {:ok, {@fact_tag, @fact_version, 0, digest, :full, value}}
  end

  defp inspect_expanded_record(_config, _id, _key, {:jido_execution_batch, _, _} = record), do: batch_events(record)
  defp inspect_expanded_record(_config, _id, _key, record), do: {:ok, record}

  @doc false
  @spec execution_address(binary()) :: {:ok, Jido.Agent.Address.t()} | :error
  def execution_address(suffix) do
    [encoded | _] = :binary.split(suffix, ":")

    with {:ok, <<131, 104, 5, _::binary>> = bytes} <- Base.url_decode64(encoded, padding: false),
         {:ok, {:jido_execution, namespace, partition, id, _}} <- decode_identity(bytes) do
      {:ok, %Jido.Agent.Address{namespace: namespace, partition: partition, id: id}}
    else
      _ -> :error
    end
  end

  defp decode_identity(bytes) do
    case :erlang.binary_to_term(bytes, [:safe]) do
      {:jido_execution, namespace, partition, agent_id, turn_id} = id
      when is_binary(namespace) and (is_binary(partition) or is_nil(partition)) and is_binary(agent_id) and
             is_binary(turn_id) ->
        {:ok, id}

      _invalid ->
        :error
    end
  rescue
    ArgumentError -> :error
  end

  defp decode_referenced(config, id, bytes, opts \\ [trusted: true]) do
    with {:ok, record} <- decode(config, bytes, opts),
         {:ok, record} <- expand_dictionary(config, record, opts) do
      expand_payloads(config, id, record, opts)
    end
  end

  defp expand_dictionary(config, {:jido_execution_dictionary, 1, _, _} = record, opts) do
    with {:ok, bytes} <- BinaryDictionary.unpack(record), do: decode(config, bytes, opts)
  end

  defp expand_dictionary(_config, record, _opts), do: {:ok, record}

  defp expand_payloads(config, id, {:jido_tool_payload_refs, 1, _} = packed, opts) do
    with {:ok, plain} <- ToolPayload.unpack(packed, &load_tool_payloads(config, id, &1, opts)),
         {:ok, record} <- Config.decode(config, plain, opts) do
      {:ok, record}
    else
      _invalid -> {:error, :invalid_execution_checkpoint}
    end
  end

  defp expand_payloads(_config, _id, record, _opts), do: {:ok, record}

  defp load_tool_payloads(config, id, :prepared, opts) do
    with true <- Keyword.get(opts, :allow_prepared, true),
         {:ok, {:jido_execution_prepared, 3, value}} <- read_prepared(config, id, opts) do
      {:ok, prepared_payloads(config, value)}
    else
      _invalid -> {:error, :invalid_execution_checkpoint}
    end
  end

  defp load_tool_payloads(config, id, {:shared, digest}, _opts)
       when is_binary(digest) and byte_size(digest) == 32 do
    with {:ok, bytes} <- SharedToolPayload.read(config, id, digest), do: {:ok, %{digest => bytes}}
  end

  defp load_tool_payloads(config, id, {:fact, hash}, opts) do
    with {:ok, bytes, _condition} <- Store.read(config.store, fact_key(id, hash)),
         {:ok, encoded} <- decode(config, bytes, opts),
         {:ok, {@fact_tag, @fact_version, 0, digest, :full, value}} <- expand_dictionary(config, encoded, opts),
         :ok <- verify_fact_digest(value, digest) do
      {:ok, ToolPayload.payloads(value)}
    else
      _invalid -> {:error, :invalid_execution_checkpoint}
    end
  end

  defp load_tool_payloads(config, id, slot, opts) do
    with {:ok, receipt} <- read_tool_receipt(config, id, slot, opts), do: ToolReceipt.payloads(config, id, receipt)
  end

  # Runic events contain domain atoms and code references. These are trusted
  # runtime records, not ingress payloads, so :safe cannot decode them.
  defp decode(config, bytes, opts \\ [trusted: true]) when is_binary(bytes) do
    case Config.decode(config, bytes, opts) do
      {:ok, value} -> {:ok, value}
      {:error, _reason} -> {:error, :invalid_execution_checkpoint}
    end
  end

  defp delete_execution(config, id) do
    with {:ok, batch_count, batch_condition} <- read_batch_count(config, id, :read),
         {:ok, head} <- FactIndex.head(config, fact_index_key(id)) do
      batch_keys = for index <- batch_count..1//-1, do: batch_key(id, index)
      prepared = prepared_key(id)

      if batch_keys == [] and batch_condition == :not_found and head == :not_found do
        delete_prepared_record(config, prepared)
      else
        delete_execution_records(config, id, batch_keys, head, prepared)
      end
    end
  end

  defp delete_prepared_record(config, prepared) do
    case Store.read(config.store, prepared) do
      {:error, :not_found} -> :ok
      {:ok, _bytes, _condition} -> delete_records(config, [prepared])
      error -> error
    end
  end

  defp delete_execution_records(config, id, batch_keys, head, prepared) do
    # Delete the records before dropping the index that names them.
    with :ok <- delete_records(config, batch_keys),
         :ok <-
           FactIndex.collect(config, fact_index_key(id), head, fn hashes ->
             delete_records(config, Enum.map(hashes, &fact_key(id, &1)))
           end) do
      delete_records(config, [prepared, key(id)])
    end
  end

  # The deletion marker holds the head of the fact index. Keep the marker until
  # all records that the head and its pages name have been removed.
  defp delete_checkpoints(config, id, batch_count, facts) do
    index = fact_index_key(id)
    batches = for number <- batch_count..1//-1, do: batch_key(id, number)

    with :ok <- delete_records(config, batches),
         :ok <-
           FactIndex.drain(config, index, facts, fn hashes ->
             delete_records(config, Enum.map(hashes, &fact_key(id, &1)))
           end) do
      delete_records(config, [prepared_key(id), key(id), index])
    end
  end

  defp delete_records(config, keys) do
    Enum.reduce_while(keys, :ok, fn key, :ok ->
      case Store.delete(config.store, key) do
        :ok -> {:cont, :ok}
        {:error, :not_found} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  defp key(id), do: @prefix <> Base.url_encode64(:erlang.term_to_binary(id), padding: false)

  defp batch_key(id, index), do: key(id) <> ":batches:" <> Integer.to_string(index)
  defp prepared_key(id), do: key(id) <> ":prepared"
  defp fact_index_key(id), do: key(id) <> ":facts:index"

  defp fact_key(id, hash) do
    key(id) <>
      ":facts:" <>
      Base.url_encode64(:erlang.term_to_binary(hash, [:deterministic]), padding: false)
  end

  defp fact_digest(value), do: :crypto.hash(:sha256, :erlang.term_to_binary(value, [:deterministic]))

  defp verify_fact_digest(value, digest) do
    if fact_digest(value) == digest, do: :ok, else: {:error, :invalid_execution_checkpoint}
  end
end
