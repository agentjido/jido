defmodule Jido.Test.ClusterGuest do
  @moduledoc false
  use Jido.Agent, name: "cluster_guest"

  def visit, do: Jido.Signal.new!("park.visit", %{}, source: "/gate")

  state do
    schema(Jido.Joi.object(%{visits: Jido.Joi.integer() |> Jido.Joi.default(0)}))
  end

  routes do
    route "park.visit" do
      action _input, context: context do
        {:ok, %{context.agent_state | visits: context.agent_state.visits + 1}}
      end
    end

    route "park.held_visit" do
      action _input, context: context do
        :ok = Jido.Test.AgentServer.RuntimeBarrier.wait()
        {:ok, %{context.agent_state | visits: context.agent_state.visits + 1}}
      end
    end
  end
end
