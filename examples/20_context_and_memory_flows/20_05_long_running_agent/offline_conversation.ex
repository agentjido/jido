defmodule Jido.Examples.ContextMemory.LongRunning.OfflineConversation do
  @moduledoc "Open one local conversation for a CLI run or a Livebook cell."
  alias Jido.Examples.ContextMemory.LongRunning.{Agent, OfflineClient, Transcript}

  def with_app(path, mode, fun) do
    instance = __MODULE__
    namespace = "example/long-running"
    address = Jido.Agent.Address.new!(namespace: namespace, id: "conversation")

    database = Path.join(path, "transcript.dets")

    case mode do
      :new -> File.mkdir!(path)
      :resume -> true = File.regular?(database)
    end

    {:ok, table} = Transcript.open(Transcript, database, address)

    try do
      {:ok, _supervisor} =
        Jido.start_link(
          name: instance,
          namespace: namespace,
          persistence: {Jido.Persistence.File, path: Path.join(path, "agent")}
        )

      try do
        if mode == :new, do: {:ok, ^address} = Jido.create_agent(instance, address, Agent)
        {:ok, _server} = Jido.activate_agent(instance, address)

        app = %{
          instance: instance,
          address: address,
          table: table,
          inference: OfflineClient,
          compaction: :deterministic
        }

        fun.(app)
      after
        :ok = Jido.stop(instance)
      end
    after
      :ok = Transcript.close(table)
    end
  end
end
