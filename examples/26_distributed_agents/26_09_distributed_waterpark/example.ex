defmodule Jido.Examples.DistributedAgents.Waterpark do
  @moduledoc "Each guest has one durable admission count regardless of which gate receives the visit."
  alias Jido.{Joi, Signal}
  alias Jido.Agent.Address

  use Jido.Agent, name: "distributed_waterpark_guest"

  state do
    schema Joi.object(%{visits: Joi.integer() |> Joi.default(0)})
  end

  routes do
    route "waterpark.enter", as: :enter do
      action _input, context: context do
        {:ok, %{context.agent_state | visits: context.agent_state.visits + 1}}
      end
    end
  end

  @doc "Supervise one placement authority on the node with the disk table."
  def authority(instance, guests, members, store, failover \\ :manual) do
    {Jido.Instance.Mesh, instance: instance, addresses: guests, members: members, store: store, failover: failover}
  end

  @doc "Build stable guest identities before assigning nodes."
  def guests(count) when is_integer(count) and count > 0 do
    for id <- 1..count, do: Address.new!(namespace: "waterpark", id: "guest-#{id}")
  end

  @doc "Send a visit through any connected gate."
  def visit(instance, address) do
    Jido.call(instance, address, Signal.new!("waterpark.enter", %{}, source: "/gates"))
  end
end
