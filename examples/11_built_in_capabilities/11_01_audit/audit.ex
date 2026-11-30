defmodule Jido.Examples.Applications.Audit.Agent do
  @moduledoc "Commits domain and built-in Audit Plugin state in one Turn."

  use Jido.Agent,
    name: "application_audit_agent",
    plugins: [{Jido.Plugin.Audit, %{max_entries: 2}}]

  state do
    schema Zoi.object(%{successes: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    route "examples.applications.audit.turn", Jido.Examples.Applications.Audit.Flow
  end
end

defmodule Jido.Examples.Applications.Audit.Flow do
  @moduledoc "Validates an event before one domain and Audit state commit."

  use Jido.Flow,
    name: "application_audit_flow",
    schema:
      Zoi.object(%{event: Zoi.map(unrecognized_keys: :preserve), fail?: Zoi.boolean()}, unrecognized_keys: :preserve),
    output_schema:
      Zoi.object(
        %{
          successes: Zoi.integer(),
          audit:
            Zoi.object(%{records: Zoi.list(Zoi.struct(Jido.Plugin.Audit.Record, unrecognized_keys: :error))},
              unrecognized_keys: :preserve
            )
        },
        unrecognized_keys: :preserve
      )

  flow do
    step "guard", input <- input() do
      if input.fail?, do: {:error, :simulated_failure}, else: {:ok, input.event}
    end

    step "commit", event <- result("guard"), inline: [context: context] do
      state = %{context.agent_state | successes: context.agent_state.successes + 1}
      record = Jido.Plugin.Audit.record(event, :accepted, metadata: %{agent_id: context.agent_id})
      {:ok, state, [record]}
    end

    output result("commit")
  end
end
