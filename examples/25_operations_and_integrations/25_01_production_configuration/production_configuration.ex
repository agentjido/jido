defmodule Jido.Examples.Operations.RuntimeAgent do
  @moduledoc "A small Agent used to prove supervised startup and shutdown."

  use Jido.Agent, name: "operations_runtime_agent"

  state do
    schema Zoi.object(%{checks: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/examples/operations/runtime"

    route "examples.operations.runtime.check", as: :check do
      action _input, context: context do
        {:ok, %{context.agent_state | checks: context.agent_state.checks + 1}}
      end
    end
  end
end

defmodule Jido.Examples.Operations.ConfiguredRuntime do
  @moduledoc "A host-application Jido instance with a stable namespace."

  use Jido,
    otp_app: :jido,
    namespace: "examples/operations/production"
end
