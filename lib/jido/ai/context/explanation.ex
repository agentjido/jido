defmodule Jido.AI.Context.Explanation do
  @moduledoc """
  Optional, content-free explanations of the context for one model attempt.

  Attach a `:telemetry` handler to `event/0`. The metadata contains
  `:explanation` and the available Agent, Turn and trace identifiers. Version 1
  distinguishes `:projected`, `:prepared`, `:replayed` and `:invoked`.
  Only the last stage means that Jido called the inference client.

  The report never contains message bodies, raw references or custom operation
  names. It does include correlation identifiers. Use opaque identifiers and
  keep the same access controls as for the source Turn. A handler must return
  quickly. Copy only the fields you need to an authorized, bounded store.
  """

  @event [:jido, :ai, :model, :context_explanation]
  @max_bytes 16_384
  @max_entries 48
  @reasons [:request_not_completed, :not_eligible, :incomplete_tool_exchange, :outside_context_window, :projected]
  @limits [
    :model_calls,
    :elapsed_ms,
    :input_tokens,
    :output_tokens,
    :total_tokens,
    :total_cost,
    :cost_unavailable,
    :usage_unavailable,
    :closed
  ]

  @doc "The opt-in telemetry event for one attempt."
  @spec event() :: [atom()]
  def event, do: @event

  @doc "Maximum size in bytes of the explanation encoded as JSON or an external Erlang term."
  @spec max_bytes() :: pos_integer()
  def max_bytes, do: @max_bytes

  @doc false
  @spec start(map(), map(), String.t() | nil) :: map() | nil
  def start(turn, context, attempt_id) do
    if :telemetry.list_handlers(@event) != [] do
      trace = if is_map(context[:trace_context]), do: context[:trace_context], else: %{}

      %{
        invoked: :atomics.new(1, []),
        react_context: turn[:react_context],
        meta: %{
          agent_id: identifier(context[:agent_id]),
          turn_id: identifier(context[:turn_id]),
          trace_id: identifier(Map.get(trace, :trace_id)),
          span_id: identifier(Map.get(trace, :span_id))
        },
        identity: %{
          version: 1,
          request_id: identifier(turn[:request_id]),
          run_id: identifier(turn[:run_id]),
          model_attempt_id: attempt_id || Jido.Id.uuid7(),
          model_call: Map.get(turn, :model_calls, 0) + 1,
          model_attempt: Map.get(turn, :model_attempt, 0) + 1
        }
      }
    end
  end

  @doc false
  @spec projected(map() | nil, map(), atom() | nil) :: :ok
  def projected(nil, _, _), do: :ok
  def projected(observer, projection, budget), do: emit(observer, projection, nil, :projected, budget)

  @doc false
  @spec observe(map() | nil, map(), map(), (-> result)) :: result when result: term()
  def observe(nil, _, _, work), do: work.()

  def observe(observer, projection, prepared, work) do
    {result, _id} = response = work.()
    {stage, budget} = outcome(:atomics.get(observer.invoked, 1), result)
    emit(observer, projection, prepared, stage, budget)
    response
  catch
    kind, reason ->
      {stage, _} = outcome(:atomics.get(observer.invoked, 1), :exception)
      emit(observer, projection, prepared, stage, nil)
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  @doc false
  @spec invoked(map() | nil) :: :ok
  def invoked(nil), do: :ok
  def invoked(observer), do: :atomics.put(observer.invoked, 1, 1)

  defp outcome(1, _), do: {:invoked, nil}
  defp outcome(0, {:error, {:budget, limit}}), do: {:prepared, limit}
  defp outcome(0, {:ok, _}), do: {:replayed, nil}
  defp outcome(0, {:error, {:recorded_failure, _, _}}), do: {:replayed, nil}
  defp outcome(0, _), do: {:prepared, nil}

  defp emit(observer, projection, prepared, stage, budget) do
    metadata = Map.get(projection, :metadata, %{})
    decisions = decisions(metadata)
    before = inventory(projection)
    final = inventory(prepared)
    entries = Enum.map(decisions || [], &entry(&1, before, final))

    record =
      Map.merge(observer.identity, %{
        stage: stage,
        client_invoked: stage == :invoked,
        budget: limit(budget),
        thread_rev: revision(metadata),
        request_digest: prepared && prepared.digest,
        projected: before.summary,
        prepared: final && final.summary,
        operations: operations(prepared, observer),
        details: details(decisions, entries),
        entry_count: length(entries),
        entries: select(entries)
      })
      |> bound()

    :telemetry.execute(@event, %{count: 1}, Map.put(observer.meta, :explanation, record))
  rescue
    # A custom context can omit or replace projection metadata. Observation
    # must not turn a successful model call into a retry.
    _error in [ArgumentError, KeyError, BadMapError, FunctionClauseError, Protocol.UndefinedError] -> :ok
  end

  defp revision(%{source: %{thread_rev: rev}}) when is_integer(rev) and rev in 0..0x7FFFFFFFFFFFFFFF, do: rev
  defp revision(_), do: nil

  defp decisions(%{projection: %{decisions: decisions}}) when is_list(decisions) do
    if Enum.all?(decisions, fn
         %{seq: seq, entry_id: _, state: _, reason: _} when is_integer(seq) and seq in 0..0x7FFFFFFFFFFFFFFF -> true
         _ -> false
       end),
       do: decisions
  end

  defp decisions(_), do: nil

  defp identifier(value) when is_binary(value) and byte_size(value) in 1..128 do
    if String.valid?(value), do: value
  end

  defp identifier(_), do: nil
  defp limit(value) when value in @limits, do: value
  defp limit(nil), do: nil
  defp limit(_), do: :unknown

  defp inventory(nil), do: nil

  defp inventory(context) do
    messages = context.request.context.messages

    {rows, bytes} =
      Enum.map_reduce(messages, %{}, fn message, totals ->
        size = :erlang.external_size(Map.delete(message, :metadata))
        {{message, size}, Map.update(totals, role(message), size, &(&1 + size))}
      end)

    grouped = Enum.group_by(rows, fn {message, _} -> source(message) end)

    %{
      messages: grouped,
      anonymous: Map.get(grouped, nil, []),
      summary: %{messages: length(messages), bytes_by_role: bytes}
    }
  end

  defp source(%{metadata: %{jido: %{source: %{type: :thread_entry, entry_id: id, seq: seq}}}}), do: {seq, id}
  defp source(_), do: nil

  defp role(%{role: role}) when role in [:system, :user, :assistant, :tool, :developer], do: role
  defp role(_), do: :other

  defp entry(decision, before, final) do
    key = {decision.seq, decision.entry_id}
    original = Map.get(before.messages, key)
    current = final && Map.get(final.messages, key)

    %{
      seq: decision.seq,
      state: if(decision.state in [:included, :excluded], do: decision.state, else: :unknown),
      reason: if(decision.reason in @reasons, do: decision.reason, else: :unknown),
      change: change(decision.state, original, current, before, final),
      role: single(original, fn {msg, _} -> role(msg) end),
      before_bytes: single(original, &elem(&1, 1)),
      after_bytes: single(current, &elem(&1, 1))
    }
  end

  defp single([message], fun), do: fun.(message)
  defp single(_, _), do: nil

  defp change(:excluded, _, _, _, _), do: :excluded
  defp change(state, _, _, _, _) when state != :included, do: :unavailable
  defp change(_, _, _, _, nil), do: :unavailable
  defp change(_, [message], [message], _, _), do: :unchanged
  defp change(_, [{_, left}], [{_, right}], _, _), do: if(right < left, do: :shortened, else: :changed)
  defp change(_, [_], nil, before, final) when final.anonymous == before.anonymous, do: :removed
  defp change(_, _, _, _, _), do: :unavailable

  defp details(nil, _), do: :unavailable
  defp details(_, entries), do: if(Enum.any?(entries, &(&1.change == :unavailable)), do: :partial, else: :complete)

  defp operations(nil, _), do: []

  defp operations(prepared, observer) do
    call = observer.identity.model_call
    module = observer.react_context
    keys = [{"model-request", "model-request:#{call}"}]
    keys = if module, do: [{"react-context", "react-context:#{inspect(module)}:#{call}"} | keys], else: keys

    for {name, key} <- keys,
        %{before_digest: left, after_digest: right} <- [Map.get(prepared.operations, key)] do
      %{name: name, changed: left != right}
    end
  end

  defp select(entries) do
    {changes, rest} =
      entries
      |> Enum.reverse()
      |> Enum.split_with(&(&1.change in [:changed, :shortened, :removed]))

    Enum.take(changes ++ rest, @max_entries)
  end

  defp bound(report) do
    record =
      report
      |> Map.put(:truncated, length(report.entries) < report.entry_count)
      |> Map.update!(:entries, &Enum.sort_by(&1, fn entry -> entry.seq end))

    cond do
      :erlang.external_size(record) <= @max_bytes and byte_size(JSON.encode!(record)) <= @max_bytes ->
        record

      report.entries == [] ->
        raise ArgumentError, "context explanation exceeds size limit"

      true ->
        bound(%{report | entries: Enum.take(report.entries, div(length(report.entries), 2))})
    end
  end
end
