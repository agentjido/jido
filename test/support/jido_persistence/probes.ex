defmodule Jido.Test.Persistence.CheckpointIdentityProbe do
  @moduledoc false
  use Jido.Agent, name: "test_checkpoint_identity"

  state do
    schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  def store_mismatched_checkpoint(store, requested_id, checkpoint_id) do
    agent = instantiate!(id: requested_id, state: %{count: 7})

    with :ok <-
           Jido.Persistence.save_agent(store, agent, namespace: "persistence-probe", revision: 3) do
      Jido.Test.Persistence.ProbeStore.rewrite_record(store, requested_id, fn record ->
        put_in(record.checkpoint.id, checkpoint_id)
      end)
    end
  end
end

defmodule Jido.Test.Persistence.CheckpointPortabilityProbe do
  @moduledoc false
  use Jido.Agent, name: "test_checkpoint_portability"

  state do
    schema Zoi.object(%{payload: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{})},
             unrecognized_keys: :preserve
           )
  end

  def store_payload(store, id, payload) do
    with :ok <-
           Jido.Persistence.save_agent(store, instantiate!(id: id),
             namespace: "persistence-probe",
             revision: 3
           ) do
      Jido.Test.Persistence.ProbeStore.rewrite_record(store, id, fn record ->
        put_in(record.checkpoint.state.payload, payload)
      end)
    end
  end
end

defmodule Jido.Test.Persistence.IndeterminateWriteProbe do
  @moduledoc false
  use Jido.Agent, name: "test_indeterminate_write"

  state do
    schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/test/persistence/indeterminate_write"

    route "test.persistence.indeterminate_write.increment", as: :increment do
      action input,
        schema:
          Zoi.object(%{request_id: Zoi.string() |> Zoi.min(1), amount: Zoi.integer()}, unrecognized_keys: :preserve),
        context: context do
        next = %{context.agent_state | count: context.agent_state.count + input.amount}

        output =
          Jido.Signal.new!(
            "test.persistence.indeterminate_write.applied",
            %{request_id: input.request_id, count: next.count},
            source: "/test/persistence/indeterminate_write"
          )

        directives = if context[:emit_reply], do: [Jido.Agent.Directive.emit(output)], else: []

        {:ok, next, directives}
      end
    end
  end
end
