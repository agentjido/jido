Code.require_file("transcript.ex", __DIR__)
Code.require_file("recall_turn.ex", __DIR__)
Code.require_file("long_running.ex", __DIR__)
Code.require_file("support/offline_client.ex", __DIR__)
Code.require_file("offline_conversation.ex", __DIR__)

defmodule Jido.Examples.ContextMemory.LongRunning.Demo do
  alias Jido.Examples.ContextMemory.LongRunning
  alias Jido.Examples.ContextMemory.LongRunning.{OfflineClient, OfflineConversation, Transcript}

  def run(args) do
    opts =
      OptionParser.parse!(args,
        strict: [turns: :integer, compaction: :string, directory: :string, prompt_cache: :boolean]
      )

    {opts, []} = opts
    turns = Keyword.get(opts, :turns, 1_000)
    true = turns >= 6

    compaction =
      case Keyword.get(opts, :compaction, "deterministic") do
        "deterministic" -> :deterministic
        "manual" -> :manual
        "model" -> {:model, "offline:archive-summary", OfflineClient}
        other -> raise ArgumentError, "unknown compaction mode #{inspect(other)}"
      end

    destination = opts[:directory]
    path = destination || Path.join(System.tmp_dir!(), "jido-transcript-#{Jido.Id.uuid7()}")

    try do
      run_at(path, turns, compaction, Keyword.get(opts, :prompt_cache, false))
      if destination, do: IO.puts("Saved transcript database in #{path}")
    after
      if is_nil(destination), do: File.rm_rf!(path)
    end
  end

  defp run_at(path, turns, compaction, cache?) do
    OfflineConversation.with_app(path, :new, fn app ->
      app = Map.merge(app, %{compaction: compaction, prompt_cache: %{enabled: cache?}})
      %{instance: instance, address: address, table: table} = app

      for number <- 1..turns do
        input = if number == turns, do: "Recall turn 1", else: "Observation #{number}"
        {:ok, %{number: ^number, status: :completed} = record} = LongRunning.ask(app, input)
        if rem(number, 4) == 0, do: :ok = compact(app, number)
        if rem(number, 100) == 0, do: IO.puts("Committed and archived #{number} Turns")

        if number == turns do
          IO.inspect(LongRunning.cache_report(record), label: "Final Turn, offline cache observations")
          true = Enum.any?(record.entries, fn entry -> entry["payload"]["role"] == "tool" end)
          true = Enum.any?(record.entries, fn entry -> inspect(entry["payload"]["content"]) =~ "Observation 1" end)
        end
      end

      ^turns = Transcript.count(table)
      {:ok, %{entries: [_ | _]}} = Transcript.read(table, 1)
      {:ok, session} = LongRunning.window(app)
      {:ok, messages} = Jido.AI.Thread.Projection.messages(session)
      false = Enum.any?(messages, &(&1.content == "Observation 1"))
      {:ok, server} = Jido.resolve_agent(instance, address)
      %{agent_revision: ^turns, agent: %{state: %{session: nil}}} = Jido.AgentServer.snapshot(server)

      IO.puts("Archived #{turns} Turns. The final Turn recalled Turn 1 by tool.")
    end)
  end

  # Compact in blocks. Keep Turn 1 as a short, attributed note in every summary.
  defp compact(%{compaction: :manual} = app, number) do
    LongRunning.compact(app, number, fn
      %{through: 0}, [%{turn: 1, messages: [user | _]} | _] -> {:ok, "Turn 1 — " <> user["content"]}
      previous, _turns -> {:ok, previous.text}
    end)
  end

  defp compact(app, _number), do: LongRunning.compact(app)
end

Jido.Examples.ContextMemory.LongRunning.Demo.run(System.argv())
