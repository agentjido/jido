defmodule Jido.Persistence.ContinuationStore.Replay do
  @moduledoc false

  alias Jido.Exec.Runtime
  alias Jido.Persistence.ContinuationStore
  alias Jido.Persistence.ContinuationStore.JoinCompletedRef
  alias Runic.Workflow.Events.JoinCompleted
  alias Runic.Workflow.{Fact, FactRef, FactResolver, Rehydration, RunnableCompleted, RunnableDispatched}

  @spec restore_lifecycle_values(list(), FactResolver.t(), :recovery | :full | MapSet.t()) ::
          {:ok, list()} | {:error, :invalid_execution_checkpoint}
  def restore_lifecycle_values(events, resolver, :recovery) do
    pending =
      struct(Runic.Workflow, runnable_events: events)
      |> Runic.Workflow.pending_runnables()
      |> MapSet.new(&{&1.runnable_id, &1.attempt})

    restore_lifecycle_values(events, resolver, pending)
  end

  def restore_lifecycle_values(events, resolver, selection) do
    events
    |> Enum.reduce_while({[], resolver}, fn event, {restored, resolver} ->
      case lifecycle_ref(event, selection) do
        {field, ref} ->
          restore_lifecycle_field(event, field, ref, resolver, restored)

        nil ->
          {:cont, {[event | restored], resolver}}
      end
    end)
    |> case do
      {:error, _reason} = error -> error
      {restored, _resolver} -> {:ok, Enum.reverse(restored)}
    end
  end

  defp restore_lifecycle_field(event, field, ref, resolver, restored) do
    resolver = FactResolver.preload(resolver, [ref.hash])

    case FactResolver.resolve(ref, resolver) do
      {:ok, fact} -> {:cont, {[Map.replace!(event, field, fact) | restored], resolver}}
      {:error, _reason} -> {:halt, {:error, :invalid_execution_checkpoint}}
    end
  end

  defp lifecycle_ref(%RunnableDispatched{input_fact: %FactRef{} = ref} = event, selection) do
    if selection == :full or MapSet.member?(selection, {event.runnable_id, event.attempt}), do: {:input_fact, ref}
  end

  defp lifecycle_ref(%RunnableCompleted{result_fact: %FactRef{} = ref}, :full), do: {:result_fact, ref}
  defp lifecycle_ref(_event, _selection), do: nil

  @spec reference_join_values(list()) :: {:ok, list()}
  def reference_join_values(events),
    do:
      {:ok,
       Enum.map(events, fn
         %JoinCompleted{result_value: nil} = event ->
           JoinCompletedRef.from_event(event)

         event ->
           event
       end)}

  @spec workflow(list(), ContinuationStore.execution_id(), ContinuationStore.profile()) ::
          {:ok, Runic.Workflow.t()} | {:error, :invalid_execution_checkpoint}
  def workflow(events, id, profile) do
    workflow = Runic.Workflow.from_events(events, nil, fact_mode: :ref)

    required = Rehydration.classify(workflow).hot

    resolver = FactResolver.new({ContinuationStore, {id, profile}})
    {workflow, resolver} = Rehydration.resolve_hot(workflow, required, resolver)
    wait_inputs = wait_input_hashes(workflow)
    required = MapSet.union(required, wait_inputs)
    {workflow, _resolver} = Rehydration.resolve_hot(workflow, wait_inputs, resolver)

    if Enum.all?(required, &match?(%Fact{}, Map.get(workflow.graph.vertices, &1))) do
      {:ok, Runic.Workflow.enable_event_emission(workflow)}
    else
      {:error, :invalid_execution_checkpoint}
    end
  end

  defp wait_input_hashes(workflow) do
    pending_ids = workflow |> Runtime.pending_waits() |> MapSet.new(& &1.id)

    for %Fact{
          meta: %{jido_wait_record: true},
          value: %{type: :jido_wait_request, id: id, input_id: input_id}
        } <- Runic.Workflow.facts(workflow),
        MapSet.member?(pending_ids, id),
        into: MapSet.new(),
        do: input_id
  end
end
