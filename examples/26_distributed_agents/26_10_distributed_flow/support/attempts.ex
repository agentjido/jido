defmodule Jido.Examples.DistributedAgents.DistributedFlow.Attempts do
  @moduledoc false

  def start, do: Agent.start(fn -> [] end)

  def attach(observer, hold) do
    :telemetry.attach_many(
      __MODULE__,
      [[:jido, :action, :start], [:jido, :action, :stop]],
      &__MODULE__.record/4,
      {observer, hold}
    )
  end

  def record([:jido, :action, phase], _, %{node_name: step}, {observer, hold}) do
    event = {phase, step, self()}
    Agent.update(observer, &[event | &1])

    if {step, phase} == hold do
      receive do
        :release -> :ok
      after
        10_000 -> exit(:test_gate_timeout)
      end
    end
  end

  def events(observer), do: Agent.get(observer, &Enum.reverse/1)
end
