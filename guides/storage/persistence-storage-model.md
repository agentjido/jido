# Storage Model

This guide explains what Jido writes to storage, which layer owns each part, and what each write result means. Read it before you choose an adapter or write your own.

Jido persistence stores versioned checkpoints of one Agent. It is not an event journal. Each save replaces the previous record for that Agent.

## Storage layers

| Layer | Owns | Does not own |
| --- | --- | --- |
| `Jido.Persistence` | Durable identity, record contents, revisions, tombstones, restore checks | Storage operations |
| Agent backend | Map a logical Agent record to one SQL row or one binary value | Lifecycle and revision decisions |
| `Jido.Persistence.Codec` | Mapping supported logical values to bytes | Keys, revisions, or atomic writes |
| `Jido.Persistence.Store` | The byte contract: read a value, write it only if a condition still holds, classify the result | Keys, record formats, revisions |
| An adapter such as `Jido.Persistence.ETS` | Storing binary keys and values atomically | What the bytes mean |

[Ecto](ecto-persistence.md) reads and writes each Agent as a SQL row.
Other adapters store the complete encoded Agent record. The compact Term
codec is the default. It encodes the recovery data in each SQL row and the
complete record for binary adapters. All adapters use the byte Store for
wake and namespace records. The default Flow layout also uses the byte Store.

## Configure one instance profile

One Jido instance owns one Store and one codec. All Agents, Flow records, and
wake records in the namespace use that profile. A Store declaration selects
the compact Term codec:

```elixir
persistence: {Jido.Persistence.File, path: "data/jido"}
```

Select tagged JSON only when you need readable files or service values:

```elixir
persistence: [
  store: {Jido.Persistence.File, path: "data/jido"},
  codec: Jido.Persistence.Codec.JSON
]
```

JSON adds size and encoding overhead. Both codecs preserve supported Elixir
values across nodes that run the same compatible application release.
The Term format records referenced module names and loads those release modules
before safe term decoding. This makes their static atoms available on a cold
node. Runtime-created atoms are not supported. Per-Agent Store or codec
overrides are rejected.

With the Term codec, you can opt in to compression for prepared execution
records, fact values, and event batches.

```elixir
persistence: [
  store: {Jido.Persistence.File, path: "data/jido"},
  execution_compression: true
]
```

The default is `false`. Both settings read compressed and uncompressed Term
records in the same namespace. Agent, wake, and execution index records use
their usual encoding.

**Upgrade of binary durable execution indexes.** This version reads the earlier
version 1 and version 2 fact indexes. After a page fills with 16 entries,
the next new fact creates a version 3 index head and a separate page.
An older Jido reader cannot open that index. Upgrade all readers and writers
of a shared Store together. The namespace manifest does not detect this
internal index change. A rollback needs a reader that supports paged
indexes or a backup from before the upgrade.

At startup, Jido creates or validates a namespace manifest. It pins the codec,
Agent, execution, and wake formats, and the wake layout. A mismatch stops the
instance before it accepts Agent work. This V3 format does not read older
persistence keys or records.

Direct Agent writes also check the namespace manifest. When none exists, the
first validated write pins its profile with compare-and-swap before it writes
the Agent record. If startup or another writer pins the namespace first, the
direct write uses that result to confirm its profile. For a Store that already
contains V3 data without a manifest, select the codec used for those records
before the first write or instance startup. Ecto also checks for a legacy
binary Agent at the requested Address when the SQL row is absent. Convert
such records separately or use a new namespace. See [Ecto persistence](ecto-persistence.md).

The examples below use this Agent and the in-memory ETS adapter:

```elixir
defmodule StorageModelGuide.ApplyPayment do
  use Jido.Action,
    name: "storage_model_guide_apply_payment",
    schema: Jido.Joi.object(%{cents: Jido.Joi.integer()})

  @impl true
  def run(%{cents: cents}, %{agent_state: state}),
    do: {:ok, %{state | paid_cents: state.paid_cents + cents}}
end

defmodule StorageModelGuide.Invoice do
  use Jido.Agent, name: "storage_model_guide_invoice"

  state do
    schema Jido.Joi.object(%{
             paid_cents: Jido.Joi.integer() |> Jido.Joi.default(0),
             note: Jido.Joi.any() |> Jido.Joi.default(nil)
           })
  end

  routes do
    route "invoice.pay", StorageModelGuide.ApplyPayment
  end
end

{:ok, _ets_supervisor} = Supervisor.start_link([Jido.Persistence.ETS], strategy: :one_for_one)

store = {Jido.Persistence.ETS, table: :storage_model_guide}
invoice = StorageModelGuide.Invoice.instantiate!(id: "inv-1001")

:ok = Jido.Persistence.save_agent(store, invoice, namespace: "billing")
```

## Identity

One record belongs to one exact `{namespace, partition, id}` key. The partition defaults to `nil`.

```elixir
{:ok, %{id: "inv-1001"}} = Jido.Persistence.load_agent(store, StorageModelGuide.Invoice, "inv-1001", namespace: "billing")

{:error, :not_found} = Jido.Persistence.load_agent(store, StorageModelGuide.Invoice, "inv-1001", namespace: "archive")

{:error, :not_found} =
  Jido.Persistence.load_agent(store, StorageModelGuide.Invoice, "inv-1001", namespace: "billing", partition: "eu")

{:error, :stable_namespace_required} = Jido.Persistence.load_agent(store, StorageModelGuide.Invoice, "inv-1001")
```

Pass `:namespace` directly, or pass `:instance` with a running Jido instance that has a namespace. The instance name and the Agent module are not part of the key, so renaming an instance keeps its records. The module is still checked: a record saved by one Agent module does not load under another. See [Instances and Tenants](../operations/configuration-and-tenant-isolation.md) for how to choose namespaces.

## What a record holds

An encoded record is one logical map passed through the instance codec. An
active record has these fields:

| Field | Meaning |
| --- | --- |
| `fmt` | Record format. Jido reads and writes format `3` only |
| `kind` | `:active` or `:tombstone` |
| `namespace`, `partition`, `agent_id` | The durable identity, checked on every read |
| `agent_module` | The module that saved the Agent |
| `vsn` | The saved Agent's version |
| `rev` | The record revision |
| `checkpoint` | The complete Agent snapshot |
| `server_turn` | Optional. The saved Flow Turn receipt, owned by `Jido.AgentServer` |

A tombstone has the same fields except `vsn`, `checkpoint`, and `server_turn`. Treat the bytes as private to Jido: read records through `Jido.Persistence`, not by decoding them in application code. A record with an extra or missing field fails validation with `{:error, {:invalid_persistence_record, :shape}}`.

## What a checkpoint holds

The checkpoint holds the whole Agent, including its definition. `Jido.Persistence.snapshot/2` returns the same form without writing to storage:

```elixir
{:ok, snapshot} = Jido.Persistence.snapshot(invoice)

[:agent, :format, :references, :state_format] = snapshot |> Map.keys() |> Enum.sort()
3 = snapshot.format
:default = snapshot.state_format
%{StorageModelGuide.ApplyPayment => <<_digest::binary-size(16)>>} = snapshot.references
```

- `agent` is the complete Agent: routes, schema, Plugins, topology, and state.
- `references` maps each executable module to the 16-byte digest of its compiled code.
- `state_format` is `:custom` when the Agent writes its own payload with the `checkpoint/2` callback of `Jido.Agent`.

Restore uses the saved definition and does not read the source definition, so a new default in source code does not change a saved Agent. A snapshot stores references to code, not the code itself. If a referenced module changed, restore fails until an explicit upgrade runs:

```elixir
stale = put_in(snapshot.references[StorageModelGuide.ApplyPayment], <<0::128>>)

{:error, %Jido.Error.ValidationError{code: :changed_reference}} = Jido.Persistence.restore(stale)
```

Checkpoints and Upgrades covers `Jido.Persistence.upgrade/3` and `Jido.Persistence.upgrade_agent/5`.

Three things are not in a checkpoint:

- Caller execution context. A pending Flow keeps its portable context in the Turn receipt instead.
- Live processes, timers, and attachments.
- Child Agent state. Each child has its own record, so saving a parent is not an atomic save of the family.

## Portable values

Everything in a record must be portable data. Jido rejects processes, ports, references, functions, improper lists, and other local runtime values before any write, and reports the path to the value:

```elixir
waiting = StorageModelGuide.Invoice.instantiate!(id: "inv-1002", state: %{note: %{owner: self()}})

{:error, %Jido.Error.ValidationError{code: :non_portable_term, path: path}} =
  Jido.Persistence.save_agent(store, waiting, namespace: "billing")

[:snapshot, :agent, :state, :note, :owner] = path
```

See [Portable Values](../data/portable-values-and-references.md) for the full rule. A Plugin can convert its own state value into a portable form with `dump/3` and `load/3`.

## Revisions

The `rev` field orders saves of one record. `Jido.AgentServer` manages it for you: it writes revision zero before a new persistent Agent reports ready, and each successful Turn writes the next revision. A direct call to `Jido.Persistence.save_agent/3` uses the options you pass.

`:revision` defaults to `0`. A stored revision cannot decrease, and changed state needs a greater revision. `:expected_revision` rejects a write based on a stale read, even when its proposed revision is greater.

```elixir
paid = %{invoice | state: %{invoice.state | paid_cents: 500}}

{:error, :conflict} = Jido.Persistence.save_agent(store, paid, namespace: "billing")

:ok = Jido.Persistence.save_agent(store, paid, namespace: "billing", revision: 1, expected_revision: 0)

{:error, :conflict} =
  Jido.Persistence.save_agent(store, paid, namespace: "billing", revision: 2, expected_revision: 0)

{:ok, %{state: %{paid_cents: 500}}, 1} =
  Jido.Persistence.load_agent_with_revision(store, StorageModelGuide.Invoice, "inv-1001", namespace: "billing")
```

Saving the identical record at the same revision succeeds, so a retry of a confirmed write does no harm. A revision check is not a writer lease. It rejects a stale write, but it does not stop two nodes from running the same Agent. See Revisions and Conflicts.

## Tombstones

`Jido.Persistence.delete_agent/4` replaces the active record with a compact
tombstone. It advances the record revision by one and retains the last Agent
revision. A delayed writer cannot bring the record back.

```elixir
:ok = Jido.Persistence.delete_agent(store, StorageModelGuide.Invoice, "inv-1001", namespace: "billing")

{:error, :deleted} = Jido.Persistence.load_agent(store, StorageModelGuide.Invoice, "inv-1001", namespace: "billing")

{:error, :conflict} =
  Jido.Persistence.save_agent(store, paid, namespace: "billing", revision: 99)
```

[Deletion and Tombstones](../durability/deletion-and-tombstones.md) covers the rules around live Agents.

## Conditions and write results

A read returns the value and a condition for the next write. The condition is one of three forms:

| Condition | Meaning |
| --- | --- |
| `:not_found` | The key must be absent |
| The exact bytes | The stored value must still equal these bytes |
| `{:token, token}` | An opaque adapter token, such as a version or ETag, must still match |

`Jido.Persistence.Store.compare_and_swap/4` never splits a write into a separate read and put. It returns one of four results:

| Result | Did the write happen? | What to do |
| --- | --- | --- |
| `:ok` | Yes | Continue |
| `{:error, :conflict}` | No | Reload, then decide again |
| `{:error, {:rejected, reason}}` | No. The adapter finished a check before the write started | Fix the cause. For example, the value is too large |
| `{:error, {:indeterminate, reason}}` or `{:error, :indeterminate}` | Unknown | Do not retry blindly. Read first, then make a domain decision |

Any other adapter error, a raise, or an invalid reply counts as indeterminate. `Jido.AgentServer` stops an activation after an uncertain write, so a new activation reads the stored truth before more work starts. See Recovery Limits.

## Other record families

Flow Turns write more than the Agent record. Jido prepares Flow execution data
and timed wake data before it commits the matching Agent receipt. The Agent
record is the commit point. A crash can leave safe auxiliary orphans, but it
cannot commit a timed wait without its wake data. Wake data uses one-minute
buckets, 64 fixed shards, and a small active-bucket index. Each shard and index
entry has a generation. Cleanup cannot remove index membership for a newer
concurrent shard write. Failed recovery reads and cleanup writes retry with an
observable warning. Runtime recovery does not scan the Store. Continuation
Storage lists the Flow records.

Use [native SQL execution tables](ecto-persistence.md#use-native-execution-tables)
on a new Ecto namespace to query both standalone executions and Agent
Turns. The manifest pins the execution format. Migration 3 adds the five
tables. Recovery verifies the ordered batches and loads only required
values. A conditional delete removes a run and all its child rows.
The byte Store inspection and export tasks do not export these rows.

For direct Durable executions on Ecto, you can opt in to
[packed checkpoints](ecto-persistence.md#pack-checkpoints-for-direct-durable-executions).
The default layout keeps separate keys. In that layout, recovery reads
the event history and loads pending inputs on demand. A large binary can
refer to an earlier full fact in the same execution. Keep that fact until
you remove the execution.

Upgrade all readers and writers of a shared store together. The current
reader accepts versions 1 and 2 of the fact index. Older readers cannot
read the version 3 index with sealed pages or the new fact references.
The namespace manifest does not check these internal formats.

## Inspect and export records

Two read-only Mix tasks read stored records:
[`mix jido.persistence.inspect`](`Mix.Tasks.Jido.Persistence.Inspect`) and
[`mix jido.persistence.export`](`Mix.Tasks.Jido.Persistence.Export`).
Each task writes JSON objects with the fields `"key"` and `"record"`.

### Select the Store

Give one Store source. Give `--instance` or `--adapter`. Do not give both.

- `--instance MyApp.Jido` uses the persistence profile of a configured Jido
  instance. It works with all Store adapters. The task loads application
  configuration. It does not start the application, the instance, or its
  Agents. Do not add `--codec`, `--path`, or `--table` with `--instance`.
- `--adapter` opens a Store directly. It accepts only `Jido.Persistence.File`
  and `Jido.Persistence.ETS`. The File adapter requires `--path`. The ETS
  adapter accepts an optional `--table`. The default table is
  `:jido_persistence`. `--codec` is `term` or `json`. The default is `term`.
  For other adapters, use `--instance`.

Each option can occur one time. The tasks do not accept positional arguments.

### Inspect one record

`mix jido.persistence.inspect` reads one exact key. It does not scan. Select
the key in one of two ways:

- `--key KEY` gives the full Store key.
- `--namespace NAMESPACE --id ID` gives an Agent Address. Add `--partition
  PARTITION` when the Agent uses a partition. The task builds the Agent record
  key from this Address.

The task reads namespace manifest, Agent, execution, tool payload, and wake
records. Other keys fail with `:unsupported_persistence_record`.

This command inspects one Agent record:

```sh
mix jido.persistence.inspect --instance MyApp.Jido --namespace billing --id inv-1001
```

### Export records

`mix jido.persistence.export` writes one JSONL line for each record under a
key prefix.

- `--prefix` selects the key prefix. The default is `jido:`, which selects all
  Jido records. Use `jido:agent:v3:` to select only Agent records.
- `--output` selects the file. The default is `-`, which writes only JSONL to
  standard output. With a file, the task writes `exported N records` when it
  completes.
- The task does not replace an existing file. Add `--force` to replace it.
- `--limit` sets the scan page size. The default is `100`. The value must be a
  positive integer. It does not limit the total count of records. The task
  reads all pages until the scan ends.

Export requires a Store adapter that implements the optional `scan/4`
callback. `Jido.Persistence.ETS` and `Jido.Persistence.File` implement it.
Other adapters fail with `:scan_not_supported`. Runtime durability does not
use this scan.

This command exports only Agent records to a new file:

```sh
mix jido.persistence.export \
  --adapter Jido.Persistence.File \
  --path data/jido \
  --codec json \
  --prefix 'jido:agent:v3:' \
  --output agent-records.jsonl
```

### Redaction and full output

By default, both tasks redact saved values:

- Agent records show metadata such as identity, revision, and status. The
  checkpoint shows only its format fields and `agent.state` as
  `"[REDACTED]"`. Other Agent values do not show. A server Turn shows only `id`, `status`,
  `expires_at`, and `completed_at`. Topology handoff data becomes
  `"[REDACTED]"`.
- Execution checkpoints, facts, and batches show only their shape: kind, field
  names, and sizes.
- Tool payloads show only their byte count. Tool receipts show only their
  version.

Two options remove redaction. Each option writes a warning to standard error.

- `inspect --full` shows all saved values of the record, including execution
  values. The warning is `WARNING: output includes full persisted data`.
- `export --include-state` shows full Agent records. Execution values still
  show only their shape. The warning is
  `WARNING: output includes full persisted Agent state`. `export` does not
  accept `--full`.

Use these options only when the terminal or the output file is safe for the
saved data.

## Telemetry

`Jido.Persistence` emits `[:jido, :persistence, :operation, :start | :stop]`. Its metadata includes `operation`, `agent_id`, `agent_module`, `agent_namespace`, `adapter_module`, and `persistence_reason`. Its stop measurements include `revision_after` on a successful write or load.

`Jido.Persistence.Store` emits `[:jido, :persistence, :store, :start | :stop]` with `operation`, `adapter_module`, and `status`. It does not report keys, values, tokens, or adapter options.

## Related

- Persistence Adapters: configure and swap a store.
- Custom Adapters: implement the byte contract.
- Durability Model: how the runtime uses this storage.
