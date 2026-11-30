defmodule Jido.Examples.OTPSupervision.Counter do
  @moduledoc "A counter placed directly in an application supervision tree."

  use Jido.Agent, name: "otp_supervision_counter", plugins: [Jido.Plugin.Timer]

  state do
    schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)

    # This standard Plugin makes Agent-owned runtime cleanup visible in the
    # process tree. This example does not schedule work.
  end

  routes do
    signal_source "/examples/basic/otp_supervision"

    route "examples.basic.otp_supervision.increment", as: :increment, defaults: %{amount: 1} do
      action %{amount: amount},
        schema: Zoi.object(%{amount: Zoi.integer()}, unrecognized_keys: :preserve),
        context: context do
        {:ok, %{context.agent_state | count: context.agent_state.count + amount}}
      end
    end
  end
end
