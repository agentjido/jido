defmodule Jido.Examples.AgentServer.CommitBeforeEffects.FailingDelivery do
  use Jido.Agent.Directive

  @schema Zoi.struct(
            __MODULE__,
            %{delivery_id: Zoi.string() |> Zoi.min(1)},
            coerce: true,
            unrecognized_keys: :error
          )

  @enforce_keys Zoi.Struct.enforce_keys(@schema)
  defstruct Zoi.Struct.struct_fields(@schema)

  def schema, do: @schema
end

defmodule Jido.Examples.AgentServer.CommitBeforeEffects.DeliveryPlugin do
  use Jido.Plugin

  alias Jido.Examples.AgentServer.CommitBeforeEffects.FailingDelivery

  @impl true
  def directives(_options), do: [FailingDelivery]

  @impl true
  def dispatch(_runtime, %FailingDelivery{} = directive, context, _options) do
    server = Jido.whereis_agent(context.jido, context.agent_id, partition: context.partition)
    snapshot = Jido.AgentServer.snapshot(server)
    send(context.turn_context.observer, {:delivery_attempted, directive.delivery_id, snapshot})
    {:error, Jido.Error.execution_error("delivery failed after commit")}
  end
end

defmodule Jido.Examples.AgentServer.CommitBeforeEffects.Counter do
  use Jido.Agent,
    name: "example_commit_before_effects",
    plugins: [Jido.Examples.AgentServer.CommitBeforeEffects.DeliveryPlugin]

  alias Jido.Examples.AgentServer.CommitBeforeEffects.FailingDelivery

  state do
    schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/examples/agent-server/commit-before-effects"

    route "examples.agent_server.commit_before_effects.increment", as: :increment do
      action %{delivery_id: delivery_id},
        schema: Zoi.object(%{delivery_id: Zoi.string() |> Zoi.min(1)}, unrecognized_keys: :preserve),
        context: context do
        state = %{context.agent_state | count: context.agent_state.count + 1}
        {:ok, state, [%FailingDelivery{delivery_id: delivery_id}]}
      end
    end
  end
end
