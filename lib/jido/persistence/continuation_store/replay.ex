defmodule Jido.Persistence.ContinuationStore.Replay do
  @moduledoc false

  alias Jido.Exec.Runtime
  alias Jido.Persistence.ContinuationStore
  alias Jido.Persistence.ContinuationStore.JoinCompletedRef
  alias Runic.Workflow.Events.JoinCompleted
  alias Runic.Workflow.{Fact, FactResolver, Rehydration}

  def reference_join_values(events),
    do:
      {:ok,
       Enum.map(events, fn
         %JoinCompleted{result_value: nil} = event ->
           JoinCompletedRef.from_event(event)

         event ->
           event
       end)}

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
