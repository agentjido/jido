defmodule Jido.Examples.StockReceipts.Recovery do
  @moduledoc "Local probe that disconnects the consumer between commit and acknowledgement."

  alias Jido.{AgentServer, Persistence}
  alias Jido.Examples.StockReceipts
  alias Jido.Signal.Bus

  @events [
    [:jido, :action, :start],
    [:jido, :agent_server, :commit],
    [:jido, :signal, :bus, :deliver],
    [:jido, :signal, :bus, :ack]
  ]

  def run(instance, first, second) do
    {:ok, supervisor} = Jido.start_link(name: instance)

    try do
      # The Bus and its cursor must survive both Agent processes.
      {:ok, bus} = Bus.start_link(name: :stock, jido: instance)

      try do
        recover(instance, bus, first, second)
      after
        GenServer.stop(bus)
      end
    after
      Supervisor.stop(supervisor)
    end
  end

  defp recover(instance, bus, first, second) do
    agent = StockReceipts.instantiate!(id: Jido.Id.uuid7())
    server = start(instance, agent)
    key = make_ref()
    probe = %{key: key, host: self(), bus: bus, id: agent.id, first: server}
    :ok = :telemetry.attach_many(key, @events, &__MODULE__.observe/4, probe)

    try do
      {:ok, [one, two]} = Bus.publish(bus, [first, second])
      :ok = wait_for(key, :detached)
      {:ok, before} = AgentServer.stop(server)

      {:ok, checkpoint} = Persistence.snapshot(before.agent)
      {:ok, restored} = Persistence.restore(checkpoint)
      replacement = start(instance, restored)
      acks = [wait_for(key, :ack), wait_for(key, :ack)]
      {:ok, final} = AgentServer.stop(replacement)

      %{
        checkpoint: restored.state,
        final: final.agent.state,
        records: [one.id, two.id],
        deliveries: drain(key, :delivery),
        actions: length(drain(key, :action)),
        acks: acks
      }
    after
      :telemetry.detach(key)
    end
  end

  defp start(instance, agent) do
    {:ok, pid} = Jido.start_agent(instance, agent)
    :ok = AgentServer.await_ready(pid)
    pid
  end

  # Commit telemetry runs in the AgentServer before it replies to the Client.
  def observe([:jido, :agent_server, :commit], _, _, %{first: server} = p) when self() == server do
    send(p.host, {p.key, :detached, Bus.unsubscribe(p.bus, "stock-count")})
  end

  def observe([:jido, :action, :start], _, %{agent_id: id}, %{id: id} = p) do
    send(p.host, {p.key, :action, :started})
  end

  def observe([:jido, :signal, :bus, :deliver], _, %{cursor: cursor}, %{bus: bus} = p) when self() == bus do
    send(p.host, {p.key, :delivery, cursor})
  end

  def observe([:jido, :signal, :bus, :ack], %{cursor: cursor}, _, %{bus: bus} = p) when self() == bus do
    send(p.host, {p.key, :ack, cursor})
  end

  def observe(_, _, _, _), do: :ok

  defp wait_for(key, event) do
    receive do
      {^key, ^event, value} -> value
    after
      5_000 -> raise "missing #{event} event"
    end
  end

  defp drain(key, event) do
    receive do
      {^key, ^event, value} -> [value | drain(key, event)]
    after
      0 -> []
    end
  end
end
