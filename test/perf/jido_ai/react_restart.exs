# Run each stage in a new VM. The fault stages halt without VM shutdown hooks.
example = Path.expand("../../../examples/20_context_and_memory_flows/20_05_long_running_agent", __DIR__)

for file <- ["transcript.ex", "recall_turn.ex", "long_running.ex", "support/offline_client.ex"],
    do: Code.require_file(file, example)

alias Jido.Examples.ContextMemory.LongRunning
alias Jido.Examples.ContextMemory.LongRunning.{Agent, OfflineClient, Transcript}

[stage, directory] = System.argv()
instance = :react_restart
namespace = "react-restart"
address = Jido.Agent.Address.new!(namespace: namespace, id: "conversation")
if stage != "recover", do: File.mkdir!(directory)
{:ok, table} = Transcript.open(Transcript, Path.join(directory, "conversation.dets"), address)

{:ok, _} =
  Jido.start_link(
    name: instance,
    namespace: namespace,
    persistence: {Jido.Persistence.File, path: Path.join(directory, "agent")}
  )

app = %{instance: instance, address: address, table: table, inference: OfflineClient, compaction: :deterministic}

case stage do
  fault when fault in ["commit", "archive", "ack", "review"] ->
    {:ok, ^address} = Jido.create_agent(instance, address, Agent)
    {:ok, _} = Jido.activate_agent(instance, address)
    {:ok, pending} = LongRunning.submit(Map.put(app, :review_tools, fault == "review"), "Recall turn 1")
    {:ok, result} = Jido.AgentServer.await(pending, 30_000)

    terminal =
      if fault == "review" do
        %{status: :waiting, waits: [wait]} = result
        option = Enum.find(wait.options, &(&1.name == "approved"))
        approval = Jido.Signal.new!("jido.ai.review.approved", option.match, source: "/tests")
        {:ok, resumed} = Jido.call(instance, address, approval, 30_000)
        true = resumed.turn_id != pending.turn_id
        resumed
      else
        result
      end

    %{status: :committed, reply: %{data: %{tool_calls: 1} = reply}} = terminal

    if fault in ["archive", "ack"] do
      :ok =
        Transcript.append(table, %{
          number: 1,
          turn_id: pending.turn_id,
          status: reply.status,
          entries: reply.session_entries
        })
    end

    if fault == "ack", do: :ok = Jido.acknowledge_turn_result(instance, address, pending.turn_id)

  "recover" ->
    {:ok, %{number: 1, status: :completed, entries: entries}} = LongRunning.recover(app)
    1 = Enum.count(entries, fn entry -> match?({:ok, %{kind: :ai_tool_attempt}}, Jido.Thread.Entry.decode(entry)) end)
    {:error, :not_found} = Transcript.pending(table)
    {:ok, restored} = Jido.activate_agent(instance, address)
    before = Jido.AgentServer.snapshot(restored).agent_revision
    {:ok, %{number: 2, status: :completed}} = LongRunning.ask(app, "Continue")
    {:ok, pid} = Jido.resolve_agent(instance, address)
    %{agent_revision: revision} = Jido.AgentServer.snapshot(pid)
    true = revision == before + 1
    2 = Transcript.count(table)
    :ok = Jido.stop(instance)
    :ok = Transcript.close(table)
end

IO.puts("Verified #{stage}")
if stage != "recover", do: System.halt(0)
