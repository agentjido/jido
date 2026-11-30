defmodule Jido.Examples.InstanceIsolation.Counter do
  @moduledoc "A counter used to prove namespace and partition isolation."

  use Jido.Agent, name: "instance_isolation_counter"

  state do
    schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/examples/instance/isolation"

    route "examples.instance.isolation.increment", as: :increment do
      action %{}, context: context do
        {:ok, %{context.agent_state | count: context.agent_state.count + 1}}
      end
    end
  end
end

defmodule Jido.Examples.InstanceIsolation do
  @moduledoc "Builds scoped Agent Addresses and sends one counter command."

  alias Jido.Signal

  def address(instance, id, partition), do: Jido.agent_address(instance, id, partition: partition)

  def increment(instance, address) do
    signal =
      Signal.new!("examples.instance.isolation.increment", %{}, source: "/examples/instance/isolation")

    Jido.call(instance, address, signal)
  end
end
