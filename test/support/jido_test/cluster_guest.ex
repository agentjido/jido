defmodule Jido.Test.ClusterGuest do
  @moduledoc false
  use Jido.Agent, name: "cluster_guest"

  state do
    schema(Jido.Joi.object(%{visits: Jido.Joi.integer() |> Jido.Joi.default(0)}))
  end

  routes do
    route "park.visit" do
      action _input, context: context do
        {:ok, %{context.agent_state | visits: context.agent_state.visits + 1}}
      end
    end

    route "park.slow_visit" do
      action input, context: context do
        Process.sleep(Map.get(input, :ms, 0))
        {:ok, %{context.agent_state | visits: context.agent_state.visits + 1}}
      end
    end
  end
end
