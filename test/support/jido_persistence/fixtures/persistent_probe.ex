defmodule Jido.Test.Persistence.PersistentProbe do
  @moduledoc false

  use Jido.Agent, name: "persistence_contract_probe"

  state do
    schema Zoi.object(%{value: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
  end

  routes do
    signal_source "/test/persistence/probe"

    route "test.persistence.probe.set", as: :set do
      action %{value: value},
        schema: Zoi.object(%{value: Zoi.integer()}, unrecognized_keys: :preserve),
        context: _context do
        {:ok, %{value: value}}
      end
    end

    route "test.persistence.probe.keep", as: :keep do
      action _input, context: context do
        {:ok, context.agent_state}
      end
    end

    route "test.persistence.probe.set_and_emit", as: :set_and_emit do
      action %{value: value},
        schema: Zoi.object(%{value: Zoi.integer()}, unrecognized_keys: :preserve),
        context: context do
        signal =
          Jido.Signal.new!(
            "test.persistence.probe.committed",
            %{value: value},
            source: "/test/persistence/probe"
          )

        directives =
          if observer = context[:observer] do
            [
              %Jido.Agent.Directive.Emit{
                signal: signal,
                dispatch: {:pid, target: observer}
              }
            ]
          else
            []
          end

        {:ok, %{value: value}, directives}
      end
    end
  end
end
