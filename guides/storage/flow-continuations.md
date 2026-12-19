# Continuation Storage

This guide shows what a durable Flow Turn writes to storage, in what order, and when those records go away. Read it to size a store for durable Flows, or to write an adapter that can back them.

For how to write and resume a waiting Flow, see [Flow Waits](../flow-runtime/flow-waits.md) and [Durable Turns and Flows](../durability/durable-turns-and-flows.livemd). This guide covers the storage underneath.

## Two kinds of record

A persistent Agent's Flow Turn uses the same adapter for two kinds of record:

| Record | Holds | Lifetime |
| --- | --- | --- |
| The Agent record | The Agent, plus a Turn receipt: the stable Turn ID, accepted Signals, safe context, Flow fingerprint, absolute expiry, and status | Replaced on each revision |
| Execution records | Flow progress: ordered event batches, produced values, and bookkeeping | Deleted after the Turn ends |

An ordinary Action Turn writes only the Agent record. No persistence means no durable Flow: a Flow with a [wait](../flow-runtime/flow-waits.md) fails with `:unsupported_host`, and a plain Flow is not restored after an interruption.

The Turn receipt is private AgentServer data. Use `Jido.Durable` for
host-neutral Flow execution or `Jido.AgentServer` for an Agent Turn.

By default, Jido reads and writes execution records through the byte Store.
The examples below show that format. With [native SQL storage](ecto-persistence.md#use-native-execution-tables),
Jido commits each batch, its facts and its wait records in one transaction.
Each tool receipt has its own row. The Agent receipt still commits the Turn.
After terminal commit, cleanup deletes the run and its child rows.

## See the records

This adapter wraps ETS and remembers which keys exist, so the example can show each record family at each stage. The key prefixes appear here only to make that visible. Treat keys as private.

```elixir
defmodule ContinuationGuide.ObservedStore do
  @behaviour Jido.Persistence.Store

  alias Jido.Persistence.ETS

  def start_link, do: Agent.start_link(fn -> MapSet.new() end, name: __MODULE__)

  @impl true
  def validate_options(opts), do: ETS.validate_options(opts)

  @impl true
  def get(key, opts), do: ETS.get(key, opts)

  @impl true
  def compare_and_swap(key, expected, value, opts) do
    with :ok <- ETS.compare_and_swap(key, expected, value, opts) do
      Agent.update(__MODULE__, &MapSet.put(&1, key))
    end
  end

  @impl true
  def delete(key, opts) do
    Agent.update(__MODULE__, &MapSet.delete(&1, key))
    ETS.delete(key, opts)
  end

  def families do
    Agent.get(__MODULE__, &MapSet.to_list/1)
    |> Enum.filter(&(String.starts_with?(&1, "jido:agent:") or String.starts_with?(&1, "jido:execution:")))
    |> Enum.frequencies_by(fn
      "jido:agent:" <> _rest -> :agent
      "jido:execution:" <> _rest -> :execution
    end)
  end
end

defmodule ContinuationGuide.ApprovalFlow do
  use Jido.Flow,
    name: "continuation_guide_approval",
    schema: Jido.Joi.object(%{refund_id: Jido.Joi.string()})

  flow do
    step "prepare", refund_id <- input(:refund_id) do
      {:ok, %{refund_id: refund_id}}
    end

    await "approval", event: "refund.approved", match: %{refund_id: result("prepare", :refund_id)}

    step "finish", approval <- result("approval") do
      {:ok, %{approved_by: approval.reviewer}}
    end

    output result("finish")
  end
end

defmodule ContinuationGuide.Refund do
  use Jido.Agent, name: "continuation_guide_refund"

  state do
    schema Jido.Joi.object(%{approved_by: Jido.Joi.string() |> Jido.Joi.default("")})
  end

  routes do
    route "refund.requested", ContinuationGuide.ApprovalFlow
  end
end

defmodule ContinuationGuide.Poll do
  def until(fun, attempts \\ 200) do
    case fun.() do
      falsy when falsy in [nil, false] and attempts > 0 ->
        Process.sleep(10)
        until(fun, attempts - 1)

      value ->
        value
    end
  end
end

{:ok, _ets_supervisor} = Supervisor.start_link([Jido.Persistence.ETS], strategy: :one_for_one)

{:ok, _pid} = ContinuationGuide.ObservedStore.start_link()

store = {ContinuationGuide.ObservedStore, table: :continuation_guide}

{:ok, _instance} =
  Jido.start_link(name: ContinuationGuide.Jido, namespace: "refunds", persistence: store)

{:ok, refund} =
  Jido.start_agent(ContinuationGuide.Jido, ContinuationGuide.Refund,
    id: "refund-1001",
    turn_timeout: :infinity
  )

:ok = Jido.AgentServer.await_ready(refund)
{:ok, address} = Jido.agent_address(ContinuationGuide.Jido, "refund-1001")

%{agent: 1} = ContinuationGuide.ObservedStore.families()
```

Revision zero is the only record so far. Now start the Flow and let it reach its wait:

```elixir
request = Jido.Signal.new!("refund.requested", %{refund_id: "rf-1"}, source: "/refunds")
{:ok, %{status: :waiting, turn_id: turn_id, waits: [wait]}} =
  Jido.call(ContinuationGuide.Jido, address, request)

%{agent: 1, execution: execution_keys} = ContinuationGuide.ObservedStore.families()
true = execution_keys > 0

{:ok, %{state: %{approved_by: ""}}, 2} =
  Jido.Persistence.load_agent_with_revision(
    ContinuationGuide.Jido,
    ContinuationGuide.Refund,
    "refund-1001"
  )
```

Acceptance writes revision one. Opening the wait writes revision two with the same Agent state. The first step's progress is in execution records. No process holds the Flow now. Kill the Worker to simulate a failure. Its replacement finds the same wait in storage.

```elixir
Process.exit(refund, :kill)

restored =
  ContinuationGuide.Poll.until(fn ->
    case Jido.resolve_agent(ContinuationGuide.Jido, address) do
      {:ok, pid} when pid != refund -> pid
      _other -> nil
    end
  end)

:ok = Jido.AgentServer.await_ready(restored)

true =
  ContinuationGuide.Poll.until(fn ->
    match?(%{work_state: :waiting, active_turn_id: ^turn_id, waits: [^wait]},
      Jido.status(ContinuationGuide.Jido, address)
    )
  end)
```

Send the approval Signal to the same Agent Address. The result identifies the original Turn. Completion commits the state with a terminal receipt in one write. Jido then deletes the execution records.

```elixir
approval =
  Jido.Signal.new!("refund.approved", %{refund_id: "rf-1", reviewer: "ana"}, source: "/refunds")

{:ok, %{status: :committed, turn_id: ^turn_id} = completed} =
  Jido.call(ContinuationGuide.Jido, address, approval)

%{approved_by: "ana"} = Jido.AgentServer.snapshot(restored).agent.state

ContinuationGuide.Poll.until(fn -> ContinuationGuide.ObservedStore.families() == %{agent: 1} end)

%{agent: 1} = ContinuationGuide.ObservedStore.families()
{:ok, ^completed} = Jido.call(ContinuationGuide.Jido, address, approval)
```

## Write order

Each write is confirmed before the next action depends on it:

1. **Preparation.** Jido writes a prepared execution record before the Agent receipt can make the Turn visible.
2. **Acceptance.** Jido saves the running receipt in a new Agent revision. This Agent record is the commit point. No Action starts before it.
3. **Progress.** Jido confirms the current execution records before it starts the next node.
4. **Wait.** Jido confirms Flow checkpoints and each timed wake before it saves the waiting Agent receipt. It saves accepted input before it acknowledges delivery, and saves wait resolution before downstream work starts.
5. **Completion.** A successful Flow saves the candidate Agent and terminal receipt in one Agent revision. A failed or cancelled Flow saves its terminal receipt with unchanged state.
6. **Collection.** After the terminal revision is durable, a background task deletes the execution records.

Collection is best effort. A failed delete does not change the Turn result, but it leaves those records behind.

## What execution records contain

Each record belongs to one execution, identified by namespace, partition, Agent ID, and Turn ID.

| Record | Purpose |
| --- | --- |
| A prepared receipt | Proves the execution identity was stored before Agent acceptance |
| A batch count | How many event batches are confirmed |
| Event batches | One key per ordered batch of workflow events |
| Facts | One key per complete produced value, with a digest |
| A fact index | The list used for collection |

The batch write is the commit point. If a writer stops between writing a batch and updating its count, the next read finds the batch and repairs the count. Each fact value carries a SHA-256 digest that recovery verifies.

## What recovery checks

A new activation rebuilds from the stored Turn receipt and execution records:

- The saved Flow fingerprint must match the loaded definition.
- Missing or corrupt required records fail recovery. Jido does not start a new Flow as a fallback.
- The saved absolute expiry stays in force. Restore grants no new timeout.
- A lost caller reply is not rebuilt. Read status and Agent state after a restore.

Recovery can repeat work that was running but not yet confirmed. It does not repeat work before the last confirmed checkpoint. An Action with external effects needs its own idempotency.

A rejected, conflicting, or uncertain save stops durable execution of the Turn, so no later step runs on progress that storage did not confirm.

## What this asks of your adapter

Execution records use the ordinary Store contract, so an adapter needs nothing extra. These points affect your choice of adapter:

- **Write rate.** Each step writes several keys, and each write is a conditional write with its own read. `Jido.Persistence.S3` is meant for low-frequency records, so measure before you use it for frequent Flow Turns.
- **Value size.** One batch or fact is one value, so adapter limits apply per step. `Jido.Persistence.S3` allows 5,000,000 bytes. Pass references to large payloads through a Flow, not the payloads.
- **`delete/2`.** Every Store adapter must support physical delete. Jido uses
  it to collect completed Flow execution records.
- **Expiry.** Jido does not apply automatic TTL. Backend eviction or an
  operator deletion can still remove a record that a waiting Flow needs.
- **Trust.** Execution records hold workflow events with atoms and code references. The selected persistence codec treats these as trusted application records. Digests detect corruption and do not authenticate a writer. Allow only your application to write to this storage.
- **Wait inputs.** One execution keeps at most 1,024 accepted wait inputs.

## Related

- [Flow Waits](../flow-runtime/flow-waits.md): declare and deliver waits.
- [Durable Turns and Flows](../durability/durable-turns-and-flows.livemd): runtime behavior of these Turns.
- [Storage Model](persistence-storage-model.md): the Agent record and write results.
