defmodule Jido.Examples.FailureOutcome do
  @moduledoc "Shows failed and committed AgentServer Turn results."

  use Jido.Agent, name: "runtime_failure_outcome"

  state do
    schema Zoi.object(%{accepted: Zoi.list(Zoi.string()) |> Zoi.default([])}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/examples/runtime/failure_outcome"
    route "examples.runtime.failure_outcome.reject", __MODULE__.Reject, as: :reject
    route "examples.runtime.failure_outcome.accept", __MODULE__.Accept, as: :accept
  end

  defmodule Reject do
    @moduledoc false
    use Jido.Action,
      name: "runtime_failure_outcome_reject",
      schema: Zoi.object(%{reason: Zoi.string() |> Zoi.min(1)}, unrecognized_keys: :preserve)

    def run(%{reason: reason}, _context) do
      {:error, Jido.Error.execution_error("Request was rejected", details: %{reason: reason})}
    end
  end

  defmodule Accept do
    @moduledoc false
    use Jido.Action,
      name: "runtime_failure_outcome_accept",
      schema: Zoi.object(%{name: Zoi.string() |> Zoi.min(1)}, unrecognized_keys: :preserve)

    def run(%{name: name}, context) do
      {:ok, %{context.agent_state | accepted: context.agent_state.accepted ++ [name]}}
    end
  end
end
