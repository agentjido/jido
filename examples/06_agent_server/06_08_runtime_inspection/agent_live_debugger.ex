defmodule Jido.Examples.AgentLiveDebugger do
  @moduledoc "A small observed Agent plus a read-only redacted inspection view."

  use Jido.Agent,
    name: "examples_agent_live_debugger",
    description: "Provides public state for a safe debugger snapshot",
    plugins: [Jido.Plugin.Timer]

  state do
    schema Zoi.object(
             %{
               status: Zoi.string() |> Zoi.default("idle"),
               secret_token: Zoi.string() |> Zoi.default("hidden"),
               result: Zoi.string() |> Zoi.default("")
             },
             unrecognized_keys: :preserve
           )
  end

  routes do
    signal_source "/examples/runtime/inspection"

    route "examples.runtime.inspection.record", as: :record_result do
      action %{result: result},
        schema: Zoi.object(%{result: Zoi.string()}, unrecognized_keys: :preserve),
        context: context do
        {:ok, %{context.agent_state | status: "complete", result: result}}
      end
    end
  end

  alias Jido.AgentServer, as: Server

  def snapshot(server) do
    committed = Server.snapshot(server)
    agent = committed.agent
    status = Server.status(server)

    %{
      agent_id: agent.id,
      agent_module: agent.module,
      state: Map.take(agent.state, [:status, :result]),
      agent_revision: committed.agent_revision,
      work_state: status.work_state,
      active_turn_id: status.active_turn_id,
      effects: status.effects
    }
  end
end
