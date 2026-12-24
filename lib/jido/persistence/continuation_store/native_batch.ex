defmodule Jido.Persistence.ContinuationStore.NativeBatch do
  @moduledoc false

  alias Jido.Durable.{Ref, Status}
  alias Jido.Persistence.Codec.Term
  alias Jido.Persistence.ContinuationStore.BinaryDictionary
  alias Jido.Persistence.Ecto.ExecutionRow, as: Row
  alias Runic.Workflow
  alias Runic.Workflow.Events.{FactProduced, JoinCompleted}
  alias Runic.Workflow.{Fact, FactRef, RunnableCompleted, RunnableDispatched}

  @invalid {:error, :invalid_execution_checkpoint}

  @type view :: %{workflow: Workflow.t() | nil, digests: map()}

  # Keep this view only in the Worker. Never copy the workflow into the
  # instance registry or use it to answer an external read.
  @spec empty() :: view()
  def empty, do: %{workflow: nil, digests: %{}}

  @spec build(Jido.Persistence.ContinuationStore.Native.t(), view(), list(), [{term(), term()}], binary()) ::
          {:ok, tuple(), view()} | {:error, term()}
  def build(scope, view, events, staged, token) do
    events = restore_staged(events, Map.new(staged))
    workflow = Workflow.from_events(events, view.workflow)

    with {:ok, facts, waits, digests} <- rows(scope, workflow, events, view.digests),
         detached = Enum.map(events, &detach(&1, digests)),
         {:ok, bytes} <- encode_events(scope.config, {1, detached}) do
      now = DateTime.utc_now()
      revision = scope.cursor.revision + 1
      changes = Map.merge(summary(scope.id, workflow, now), %{updated_at: now, revision: revision, write_token: token})

      batch = %{
        run_id: scope.cursor.run_id,
        revision: revision,
        events: bytes,
        event_count: length(events),
        write_token: token,
        inserted_at: now
      }

      digest = checksum(batch, scope.cursor.write_token, facts ++ waits)
      request = {:append, scope.cursor, changes, Map.put(batch, :digest, digest), facts, waits}
      {:ok, request, %{workflow: workflow, digests: digests}}
    end
  end

  # Use the same batch-local dictionary as separate checkpoints. This
  # replaces repeated Runic identities, never application data in SQL.
  defp encode_events(%{codec: Term, execution_compression: false}, record) do
    with {:ok, bytes} <- Term.encode(record),
         do: BinaryDictionary.encode(bytes, BinaryDictionary.identity_patterns(record))
  end

  defp encode_events(config, record), do: Row.encode(config, record)

  defp decode_events(config, bytes) do
    case Row.decode(config, bytes) do
      {:ok, {:jido_execution_dictionary, 1, _, _} = dictionary} ->
        with {:ok, original} <- BinaryDictionary.unpack(dictionary), do: Row.decode(config, original)

      result ->
        result
    end
  end

  defp summary({:jido_execution, namespace, _, _, id}, workflow, now) do
    ref = %Ref{namespace: namespace, id: id}
    status = Status.new(ref, workflow)
    state = if workflow.runnable_events == [] and status.state == :failed, do: :ready, else: status.state

    %{
      status: Atom.to_string(state),
      next_wake_at: status.next_wake_at,
      completed_at: if(state in [:completed, :failed], do: now),
      result: if(state == :completed, do: Row.json(elem(Jido.Exec.Result.project(workflow), 1))),
      error: if(state in [:failed, :uncertain], do: error_name(workflow))
    }
  end

  defp error_name(workflow) do
    case Jido.Exec.Result.project(workflow) do
      {:error, %{__struct__: module}} -> inspect(module)
      _ -> "execution_failed"
    end
  end

  defp restore_staged(events, staged) do
    Enum.map(events, fn
      %FactProduced{hash: hash} = e -> %{e | value: Map.get(staged, hash, e.value)}
      event -> event
    end)
  end

  defp rows(scope, workflow, events, known) do
    Enum.reduce_while(events, {:ok, [], [], known}, fn event, acc ->
      add_fact(scope, fact(event, workflow), acc)
    end)
  end

  defp add_fact(_, nil, acc), do: {:cont, acc}

  defp add_fact(scope, {hash, value, kind}, {:ok, _, _, digests} = acc) do
    case Map.fetch(digests, Row.key(hash)) do
      {:ok, digest} ->
        if Row.digest(value) == digest, do: {:cont, acc}, else: {:halt, {:error, :fact_value_conflict}}

      :error ->
        case Row.fact(scope.config, scope.cursor.run_id, scope.cursor.revision + 1, hash, value, kind) do
          {:ok, row} -> {:cont, include(row, acc)}
          error -> {:halt, error}
        end
    end
  end

  defp include(row, {:ok, facts, waits, digests}) do
    {facts, waits} = if Map.has_key?(row, :wait_id), do: {facts, [row | waits]}, else: {[row | facts], waits}
    {:ok, facts, waits, Map.put(digests, row.fact_hash, row.digest)}
  end

  defp fact(%FactProduced{meta: %{jido_wait_record: true}} = e, _), do: {e.hash, e.value, Row.wait(e.value)}
  defp fact(%FactProduced{} = e, workflow), do: {e.hash, e.value, %{step_name: name(e.ancestry, workflow)}}
  defp fact(%JoinCompleted{} = e, _), do: {e.result_fact_hash, e.result_value, %{step_name: nil}}
  defp fact(_, _), do: nil

  defp name({producer, _}, workflow) do
    case Map.get(workflow.graph.vertices, producer) do
      %{name: name} when is_binary(name) -> Jido.Persistence.Ecto.AgentRow.text(name)
      _ -> nil
    end
  end

  defp name(_, _), do: nil

  defp detach(%FactProduced{} = event, _), do: %{event | value: nil}
  defp detach(%JoinCompleted{} = event, _), do: %{event | result_value: nil}
  defp detach(%RunnableDispatched{} = e, known), do: %{e | input_fact: ref(e.input_fact, known)}
  defp detach(%RunnableCompleted{} = e, known), do: %{e | result_fact: ref(e.result_fact, known)}
  defp detach(e, _), do: e

  defp ref(%Fact{hash: hash, value: value} = fact, known) do
    if Map.get(known, Row.key(hash)) == Row.digest(value),
      do: struct!(FactRef, Map.delete(Map.from_struct(fact), :value)),
      else: fact
  end

  defp ref(other, _), do: other

  # Verify the complete prefix, including the previous write token and every
  # fact in each batch. A missing row must never look like a new execution.
  @spec restore(Jido.Persistence.ContinuationStore.Native.t(), {list(), list(), list()}) ::
          {:ok, list(), map()} | {:error, :invalid_execution_checkpoint}
  def restore(scope, {checkpoints, facts, waits}) do
    rows = facts ++ waits
    grouped = Enum.group_by(rows, & &1.revision)
    digests = Map.new(rows, &{&1.fact_hash, &1.digest})

    with true <- length(checkpoints) == scope.cursor.revision,
         true <- map_size(digests) == length(rows),
         true <- Enum.all?(rows, &(&1.revision in 1..scope.cursor.revision//1)),
         {:ok, batches} <- decode_batches(scope, checkpoints, grouped) do
      {:ok, batches |> Enum.reverse() |> Enum.concat(), digests}
    else
      _ -> @invalid
    end
  rescue
    _ in [ArgumentError, KeyError, MatchError, FunctionClauseError, BadMapError] -> @invalid
  end

  defp decode_batches(scope, rows, grouped) do
    cursor = scope.cursor

    result =
      Enum.reduce_while(rows, {0, cursor.run_id, []}, fn row, {i, prev, batches} ->
        with true <- row.revision == i + 1,
             true <- checksum(row, prev, Map.get(grouped, i + 1, [])) == row.digest,
             {:ok, {1, [_ | _] = events}} <- decode_events(scope.config, row.events),
             true <- length(events) == row.event_count do
          {:cont, {i + 1, row.write_token, [events | batches]}}
        else
          _ -> {:halt, @invalid}
        end
      end)

    case result do
      {_, token, batches} when token == cursor.write_token -> {:ok, batches}
      _ -> @invalid
    end
  end

  defp checksum(batch, previous, rows) do
    facts = rows |> Enum.map(&{&1.fact_hash, &1.digest}) |> Enum.sort()
    Row.digest({batch.run_id, batch.revision, previous, batch.write_token, batch.events, facts})
  end
end
