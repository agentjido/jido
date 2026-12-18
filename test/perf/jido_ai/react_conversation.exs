# Run each profile in its own VM. Keep the archived data for replay and crash checks.
Code.require_file("conversation_report.exs", __DIR__)
example = Path.expand("../../../examples/20_context_and_memory_flows/20_05_long_running_agent", __DIR__)
for file <- ["transcript.ex", "recall_turn.ex", "long_running.ex"], do: Code.require_file(file, example)

defmodule Jido.Test.Perf.Conversation.Store do
  @behaviour Jido.Persistence.Store
  alias Jido.Persistence.File, as: Disk
  defdelegate validate_options(opts), to: Disk
  defdelegate delete(key, opts), to: Disk
  defdelegate scan(prefix, cursor, limit, opts), to: Disk
  defdelegate get(key, opts), to: Disk

  def put(key, value, opts), do: measure(Disk.put(key, value, opts), value)

  def compare_and_swap(key, expected, value, opts),
    do: measure(Disk.compare_and_swap(key, expected, value, opts), value)

  defp measure(:ok, value) do
    :ets.update_counter(__MODULE__, :written, byte_size(value), {:written, 0})
    :ok
  end

  defp measure(error, _value), do: error
end

defmodule Jido.Test.Perf.Conversation.Lookup do
  use Jido.Action,
    name: "history_lookup",
    description: "Return a deterministic 2 KiB tool result",
    schema: Jido.Joi.object(%{id: Jido.Joi.string()})

  @impl true
  def run(%{id: id}, _context) do
    bytes = for n <- 1..48, into: <<>>, do: :crypto.hash(:sha256, [id, <<n>>])
    {:ok, %{text: Base.encode64(bytes)}}
  end
end

defmodule Jido.Test.Perf.Conversation.Agent do
  use Jido.AI.Agent, name: "history_benchmark"

  ai do
    reasoning Jido.AI.Reasoning.ReAct

    tools do
      action Jido.Test.Perf.Conversation.Lookup
    end
  end
end

defmodule Jido.Test.Perf.Conversation.Guard do
  use Jido.Action, name: "history_guard", schema: Jido.Joi.map()

  @impl true
  def run(%{call: %{id: id}} = params, _context) do
    case {Map.has_key?(params, :outcome), String.slice(id, -3..-1)} do
      {false, "1-1"} -> {:ok, %{allowed: false, reason: "Check the reference.", retryable?: true}}
      {true, "2-1"} -> {:ok, %{allowed: false, reason: "Result withheld."}}
      _ -> {:ok, %{allowed: true}}
    end
  end
end

defmodule Jido.Test.Perf.Conversation.GuardedAgent do
  use Jido.AI.Agent, name: "history_guarded"

  alias Jido.Test.Perf.Conversation.Guard

  ai do
    reasoning Jido.AI.Reasoning.ReAct

    tools do
      action Jido.Test.Perf.Conversation.Lookup
    end
  end

  def jido_react_guards, do: %{tool_call: Guard, tool_result: Guard}
end

defmodule Jido.Test.Perf.Conversation.Client do
  @behaviour Jido.AI.InferenceClient

  @impl true
  def generate_text(model, context, _options) do
    [{:request, number, rounds}] = :ets.lookup(__MODULE__, :request)
    index = :ets.update_counter(__MODULE__, :calls, 1, {:calls, 0})
    :ets.insert(__MODULE__, {index, context.messages})

    {reason, message} =
      if index <= rounds do
        calls =
          for item <- 1..2 do
            id = "call-#{number}-#{index}-#{item}"
            ReqLLM.ToolCall.new(id, "history_lookup", JSON.encode!(%{id: id}))
          end

        {:tool_calls, ReqLLM.Context.assistant("", tool_calls: calls)}
      else
        {:stop, ReqLLM.Context.assistant("Done. " <> String.duplicate("x", 400))}
      end

    {:ok, %ReqLLM.Response{id: "offline", model: model, context: context, finish_reason: reason, message: message}}
  end

  for {name, arity} <- Jido.AI.InferenceClient.behaviour_info(:callbacks), name != :generate_text do
    args = Macro.generate_arguments(arity, __MODULE__)
    @impl true
    def unquote(name)(unquote_splicing(args)), do: {:error, :unsupported_offline_operation}
  end
end

defmodule Jido.Test.Perf.Conversation do
  alias Jido.{AgentServer, Session, Thread}
  alias Jido.Examples.ContextMemory.LongRunning
  alias Jido.Examples.ContextMemory.LongRunning.Transcript
  alias Jido.Test.Perf.Conversation.{Agent, Client, GuardedAgent, Store}
  @limits %{max_messages: 64, max_bytes: 200_000}

  def run(["--profile", "quick"]) do
    run(["bounded", "tools", "2", "tmp/perf/jido_ai/react-#{Jido.Id.uuid7()}"])
  end

  def run(["report", output]), do: Jido.Test.Perf.Conversation.Report.write!(output)

  def run([mode, load, count, output]) when mode in ["full", "bounded"] and load in ["simple", "tools", "guarded"] do
    turns = String.to_integer(count)
    true = turns in 1..1_000 and (mode != "full" or turns <= 32)
    rounds = if load == "simple", do: 0, else: 3
    agent = if load == "guarded", do: GuardedAgent, else: Agent
    File.mkdir_p!(Path.dirname(output))
    File.mkdir!(output)
    IO.puts("Conversation results in #{output}")

    {revision, 0} = System.cmd("git", ["rev-parse", "HEAD"])
    {changes, 0} = System.cmd("git", ["status", "--porcelain"])

    File.write!(
      Path.join(output, "run.json"),
      JSON.encode!(%{
        git_revision: String.trim(revision),
        checkout_dirty: changes != "",
        load: load,
        mode: mode,
        turns: turns,
        schedulers: System.schedulers_online(),
        elixir: System.version(),
        otp: System.otp_release(),
        runic: to_string(Application.spec(:runic, :vsn))
      })
    )

    :ets.new(Store, [:named_table, :public])
    :ets.new(Client, [:named_table, :public])
    1 = :erlang.trace_pattern({Transcript, :indexed, 2}, true, [:call_count])
    ns = "react-conversation"
    address = Jido.Agent.Address.new!(namespace: ns, id: "conversation")
    {:ok, table} = Transcript.open(Transcript, Path.join(output, "transcript.dets"), address)

    {:ok, _} =
      Jido.start_link(
        name: __MODULE__,
        namespace: ns,
        persistence: {Store, path: Path.join(output, "agent")},
        agent_server: [turn_timeout: 120_000]
      )

    try do
      {:ok, ^address} = Jido.create_agent(__MODULE__, address, agent)
      {:ok, _} = Jido.activate_agent(__MODULE__, address)

      app = %{
        agent: agent,
        instance: __MODULE__,
        address: address,
        table: table,
        inference: Client,
        compaction: :deterministic,
        window: Map.put(@limits, :max_session_bytes, 524_288)
      }

      run_turns(app, mode, turns, rounds, output)

      ^turns = Transcript.count(table)
      :ok = verify_archive(table, turns, rounds)
      {:ok, server} = Jido.resolve_agent(__MODULE__, address)
      %{agent_revision: ^turns, agent: %{state: %{session: nil}}} = AgentServer.snapshot(server)
      {:ok, %{entries: [first | _]}} = Transcript.read(table, 1)
      {:ok, %{payload: %{"content" => "Request 1"} = payload}} = Thread.Entry.decode(first)
      {:ok, %{excerpt: excerpt}} = Jido.Exec.run(LongRunning.RecallTurn, %{number: 1}, %{transcript_table: table})
      true = excerpt == JSON.encode!(payload)
      IO.puts("Verified #{turns} archived Turns and exact recall of Turn 1")
    after
      Jido.stop(__MODULE__)
      Transcript.close(table)
    end

    Jido.Test.Perf.Conversation.Report.write!(output)
  end

  defp run_turns(app, mode, turns, rounds, output) do
    for n <- 1..turns do
      row = measure(app, mode, n, rounds)
      File.write!(Path.join(output, "turns.jsonl"), [JSON.encode!(row), "\n"], [:append])
      if n <= 3 or rem(n, 16) == 0 or n == turns, do: IO.puts(JSON.encode!(row))
    end
  end

  # Re-read the archive after the measured run. This deliberate full scan
  # checks storage integrity and is never part of the next request.
  defp verify_archive(table, turns, rounds) do
    expected = if rounds == 0, do: 4, else: 22

    ids =
      for n <- 1..turns, reduce: MapSet.new() do
        seen ->
          {:ok, %{number: ^n, status: :completed, entries: entries, turn_id: id}} = Transcript.read(table, n)
          ^expected = length(entries)
          {:ok, %{payload: %{"content" => input}}} = Thread.Entry.decode(hd(entries))
          true = input == "Request #{n}"
          Enum.reduce(entries, MapSet.put(seen, id), fn entry, acc -> MapSet.put(acc, Map.fetch!(entry, "id")) end)
      end

    true = MapSet.size(ids) == turns * (expected + 1)
    :ok
  end

  defp measure(app, mode, n, rounds) do
    :ets.delete_all_objects(Client)
    :ets.insert(Client, {:request, n, rounds})
    written = :ets.lookup_element(Store, :written, 2, 0)
    {before, _} = :erlang.statistics(:reductions)
    :erlang.trace_pattern({Transcript, :indexed, 2}, :restart, [:call_count])
    start = System.monotonic_time(:microsecond)
    session = history(app, mode, n)
    {:call_count, reads} = :erlang.trace_info({Transcript, :indexed, 2}, :call_count)
    request = %{number: n, turn_id: Jido.Id.uuid7()}

    signal =
      app.agent.request_signal!(%{
        input: "Request #{n}",
        instructions: "Answer.",
        model: "bench:deterministic",
        context: @limits,
        limits: %{
          model_calls: rounds + 1,
          tool_rounds: max(1, rounds),
          tool_calls: max(1, rounds * 2),
          retries: 0,
          elapsed_ms: 120_000
        }
      })

    :ok = Transcript.reserve(app.table, request)
    encoded = Session.encode(session)

    pending =
      Jido.submit(__MODULE__, app.address, signal,
        context: %{jido_ai_session: encoded, jido_ai_inference_client: Client, transcript_table: app.table},
        turn_id: request.turn_id,
        result_handoff: true
      )

    {:ok, %{status: :committed, durability: :durable, reply: %{data: data}}} = AgentServer.await(pending, 130_000)
    {:ok, record} = LongRunning.recover(app)
    elapsed = System.monotonic_time(:microsecond) - start
    {last, _} = :erlang.statistics(:reductions)
    bytes = :ets.lookup_element(Store, :written, 2) - written

    true = data.status == :completed and data.tool_rounds == rounds and data.tool_calls == 2 * rounds
    check_tools!(app.agent, data, n)

    true = :ets.lookup_element(Client, :calls, 2) == rounds + 1
    true = record.entries == data.session_entries and record.turn_id == request.turn_id and record.number == n

    1 =
      Enum.count(record.entries, fn entry -> match?({:ok, %{kind: :ai_request_outcome}}, Thread.Entry.decode(entry)) end)

    if rem(n, 16) == 0 or n == 1000, do: Enum.each(Process.list(), &:erlang.garbage_collect/1)
    :erlang.garbage_collect()
    vm = :erlang.memory(:total)
    check_prompts!(app, n, record, rounds)
    archive = :erlang.external_size({:pending, request}) + :erlang.external_size({n, {n - 1, record}})

    %{
      turn: n,
      history_reads: reads,
      us: elapsed,
      reductions: last - before,
      written: bytes + archive,
      archive: archive,
      session_bytes: byte_size(JSON.encode!(encoded)),
      entries: length(record.entries),
      vm_bytes: vm,
      tools: data.tool_calls,
      tool_errors: data.tool_errors,
      calls: rounds + 1
    }
  end

  defp check_tools!(Agent, %{tool_errors: 0}, _n), do: :ok

  defp check_tools!(GuardedAgent, %{tool_errors: 2, retries: 0, tool_attempts: attempts}, n) do
    expected = for round <- 1..3, item <- 1..2, do: "call-#{n}-#{round}-#{item}"
    ^expected = Enum.map(attempts, & &1.tool_call_id)

    [
      %{
        rejection_stage: :tool_call,
        execution_status: :skipped,
        output: %{"error" => %{"type" => "tool_call_rejected"}}
      },
      %{status: :ok},
      %{
        rejection_stage: :tool_result,
        execution_status: :ok,
        output: %{"error" => %{"type" => "tool_result_withheld"}}
      },
      %{status: :ok},
      %{status: :ok},
      %{status: :ok}
    ] = attempts

    :ok
  end

  # The reference uses the committed entries, independently of the archive
  # index. A maximum of 64 messages cannot reach past 32 complete pairs.
  # Do this outside the timed request.
  defp check_prompts!(app, n, record, rounds) do
    first = max(1, n - if(rounds == 0, do: 32, else: 6))
    first = if n <= 16, do: 1, else: first

    previous =
      for i <- first..(n - 1)//1 do
        {:ok, previous} = Transcript.read(app.table, i)
        previous.entries
      end

    full =
      (List.flatten(previous) ++ record.entries)
      |> Enum.map(fn value ->
        {:ok, entry} = Thread.Entry.decode(value)
        entry
      end)

    attempts =
      full
      |> Enum.with_index()
      |> Enum.filter(fn {entry, _} -> entry.kind == :ai_model_attempt end)
      |> Enum.take(-(rounds + 1))

    true = length(attempts) == rounds + 1

    for {{_, position}, call} <- Enum.with_index(attempts, 1) do
      reference = Session.append(Session.new(id: app.address.id, now: 0), Enum.take(full, position))
      {:ok, projection} = Jido.AI.Thread.Projection.context(reference, @limits)
      [instruction | actual] = :ets.lookup_element(Client, call, 2)
      true = instruction == ReqLLM.Context.system("Answer.", metadata: %{jido: %{source: %{type: :agent_instructions}}})

      unless Enum.map(actual, &identity/1) == Enum.map(projection.context.messages, &identity/1) do
        raise "prompt mismatch at #{n}/#{call} " <>
                inspect({hd(actual), hd(projection.context.messages)}, limit: 40, printable_limit: 100)
      end
    end
  end

  defp identity(message), do: update_in(message.metadata.jido.source, &Map.delete(&1, :seq))

  defp history(app, "bounded", _) do
    {:ok, session} = LongRunning.window(app)
    session
  end

  defp history(app, "full", n) do
    batches =
      for i <- 1..(n - 1)//1 do
        {:ok, record} = Transcript.read(app.table, i)

        for value <- record.entries do
          {:ok, entry} = Thread.Entry.decode(value)
          entry
        end
      end

    Session.append(Session.new(id: app.address.id, now: 0), List.flatten(batches))
  end
end

Jido.Test.Perf.Conversation.run(System.argv())
