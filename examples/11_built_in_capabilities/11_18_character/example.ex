defmodule Jido.Examples.FieldGuide do
  @moduledoc "Advance one field guide by the number of days in a completed assignment."

  use Jido.Agent, name: "field_guide"
  use Jido.Character.DSL

  character do
    name "Ada"

    identity do
      role "Guide"
      age 28
      age_days 0
    end
  end

  def finish_assignment(agent, days) do
    signal =
      character_evolve_signal!(%{version: agent.state.character.version, days: days},
        source: "/examples/11/18/assignments"
      )

    # Only the trusted assignment service can authorize an elapsed-time change.
    cmd(agent, signal, context: %{allow_character_change: true})
  end
end
