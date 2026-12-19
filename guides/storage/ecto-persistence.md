# Ecto Storage

Use your application's Ecto repository with PostgreSQL or single-node SQLite.
Your application owns the repository, database and migrations.

Jido stores each Agent in one row in `jido_agents`. You can query ordinary
state with SQL under either codec. Jido restores the Agent from this row.
The separate `jido_persistence_records` table holds namespace manifests,
wakes and, by default, execution records. Use [native execution tables](#use-native-execution-tables)
to query Durable status, waits and step results in SQL.

The code here runs in your application and needs a database, so the examples are fragments.

## Add the dependencies

`:ecto_sql` is optional for Jido, so add it and a driver to your application.

<!-- partial -->
```elixir
defp deps do
  [
    {:jido, github: "agentjido/jido", branch: "main"},
    {:ecto_sql, "~> 3.14"},
    {:postgrex, "~> 0.19 or ~> 1.0"}
  ]
end
```

Use `{:ecto_sqlite3, "~> 0.24.1"}` in place of `:postgrex` for SQLite. Jido must compile with `:ecto_sql` present. Otherwise `Jido.Persistence.Ecto` rejects its options with an error that says it requires the optional dependency at compile time.

## Create the tables

The adapter does not run migrations. Generate a migration in your application and call the versioned helper:

<!-- partial -->
```elixir
defmodule MyApp.Repo.Migrations.CreateJidoPersistenceRecords do
  use Ecto.Migration

  def up, do: Jido.Persistence.Ecto.Migration.up(version: 3)
  def down, do: Jido.Persistence.Ecto.Migration.down(version: 3)
end
```

Always pin `:version`. Without it the helper uses the latest version, and a later Jido release could change what an old migration does. `Jido.Persistence.Ecto.Migration.current_version/0` returns the latest version, which is `3`.

Version 3 adds five execution tables. Version 2 still works for separate
and packed execution records. To add the new tables to a version 2 database,
leave the old migration unchanged. Add this migration.

<!-- partial -->
```elixir
defmodule MyApp.Repo.Migrations.AddJidoExecutions do
  use Ecto.Migration

  def up, do: Jido.Persistence.Ecto.Migration.up(from: 2, version: 3)
  def down, do: Jido.Persistence.Ecto.Migration.down(from: 2, version: 3)
end
```

Use the same `:prefix` and `:table` options as the original migration.
The migration leaves existing records in place. Its rollback drops the
five tables and their data. Complete or back up native executions first.

Version 2 includes the version 1 byte table and the new Agent table. For a
database that already has version 1, add a separate migration. Pass
`from: 1, version: 2` to both callbacks. This creates or drops only the
Agent table. Leave the old migration pinned at version 1.

**Breaking change for pre-release data.** The migration changes the schema
only. It does not convert existing Agents. Stop old writers before the
change. Use a fresh namespace for new data. For data that you must retain,
back up the old database and plan a separate conversion before switching.
Jido rejects a namespace pinned to the old binary Agent format. Do not
delete its manifest to bypass this check. Older records can predate the
manifest. When the SQL row is absent, Jido checks the exact byte key before
it reports a missing Agent or creates a new row. An existing binary record,
including a tombstone, returns `{:error, :legacy_agent_record}`. Convert it
separately or use a new namespace.

## Use Mesh with Ecto

The Mesh authority decodes Agent records and writes the SQL rows. Install
compatible Agent and plugin code on the authority and its peers. If a stored
upgrade must read a retired module, pass its module atom in `:legacy_modules`
to `Jido.Persistence.upgrade_agent/5`. This option applies only to the upgrade
read. The new checkpoint must load without the retired module.

## Inspect an Agent

For example, find invoices and their status in PostgreSQL. In SQLite,
replace `state ->> 'status'` with `json_extract(state, '$.status')`.

```sql
SELECT agent_id, partition, agent_module, revision, agent_revision,
       state ->> 'status' AS status, turn_id, turn_status, updated_at
FROM jido_agents
WHERE namespace = 'my-app/primary' AND record_kind = 'active'
ORDER BY updated_at DESC
LIMIT 20
```

An active row can refer to a stopped Agent. Deletion leaves a tombstone
with no state. The `key` column encodes the full Address. A lookup index
covers `namespace`, `agent_id` and `partition`. Text identifiers that start
with `~` get an extra `~`. Non-text identifiers use a `~b64:` prefix.

The `state` column contains the checkpoint state after any Agent or Plugin
conversion. The `state_format` column identifies default or custom conversion.
Simple values, lists and maps use JSON. Atoms appear as strings. Values
that need a lossless representation, such as tuples and arbitrary bytes,
appear as `{"$jido":"opaque"}`. The private `recovery` column holds these
values, type information, the saved definition and other recovery data.
Protect access to both columns. State can contain private application data.

Use SQL for reads only. Direct edits bypass the write token, validation and
revision checks. Use the Jido API for all Agent changes.

## Binary records

The `jido_persistence_records` table has three binary, non-null columns.

| Column | Purpose |
| --- | --- |
| `key` | Primary key. The binary storage key |
| `value` | The stored bytes |
| `write_token` | Random bytes rewritten on every write. A write of identical bytes still changes a column, so the affected-row count stays reliable |

## Configure an instance

Set the adapter on your Jido module and give it a stable namespace. Without one, starting a persistent Agent returns a `Jido.Error.ValidationError`.

<!-- partial -->
```elixir
defmodule MyApp.Jido do
  use Jido,
    otp_app: :my_app,
    namespace: "my-app/primary",
    persistence: {Jido.Persistence.Ecto, repo: MyApp.Repo}
end
```

Start the repository before the instance:

<!-- partial -->
```elixir
children = [
  MyApp.Repo,
  MyApp.Jido
]

Supervisor.start_link(children, strategy: :one_for_one, name: MyApp.Supervisor)
```

Then use the instance as you would with any other adapter:

<!-- partial -->
```elixir
{:ok, invoice} =
  Jido.start_agent(MyApp.Jido, MyApp.Invoice, id: "inv-1001")

:ok = Jido.AgentServer.await_ready(invoice)
```

## Use native execution tables

Run migration 3 before you start the instance. Select an unused namespace
and set the layout on the persistence profile. This choice applies to
direct `Jido.Durable` calls and durable Agent Flow Turns.

<!-- partial -->
```elixir
defmodule MyApp.NativeJido do
  use Jido,
    otp_app: :my_app,
    namespace: "my-app/native",
    persistence: [
      store: {Jido.Persistence.Ecto, repo: MyApp.Repo},
      execution_layout: :native
    ]
end
```

Do not combine this with `direct_execution_layout: :packed`. The namespace
manifest pins native or binary storage. Do not remove a manifest to switch
formats. Keep old executions on their original profile until they finish.
Moving a reference to a different namespace changes its identity. There is
no automatic backfill. Upgrade all Mesh members together. The authority
keeps the repository and checks the owner before it accepts a write.

| Default table | Contents |
| --- | --- |
| `jido_executions` | One row per execution. Identity, input, revision, status, next wake, result, error class and timestamps |
| `jido_execution_checkpoints` | One row per revision. Ordered Runic events, event count, write token and digest |
| `jido_execution_facts` | One value per fact occurrence. Includes the step name when available |
| `jido_execution_waits` | Wait requests, accepted inputs and resolutions with the wait ID, deadline or Signal ID |
| `jido_execution_tool_receipts` | One confirmed result per tool slot, with the call signature |

Use `run_id` to join the rows. It changes if an ID is reused after deletion.
For a custom byte table, get the names from
`Jido.Persistence.Ecto.Execution.tables(schema.__schema__(:source), repo.__adapter__())`.
Keep SQLite foreign keys enabled. The execution row and the new checkpoint,
fact and wait rows commit in one transaction. A changed write token or
revision rejects the transaction. Each tool receipt has its own conditional
insert. Use idempotency keys for external effects that can occur before the
receipt commits.

Find open waits with this read-only query. Times for wakes, deadlines and
accepted inputs are Unix milliseconds.

```sql
SELECT e.execution_id, e.agent_id, e.partition, e.next_wake_at,
       w.wait_id, w.deadline
FROM jido_executions AS e
JOIN jido_execution_waits AS w ON w.run_id = e.run_id
WHERE e.namespace = 'my-app/native'
  AND e.status = 'waiting' AND w.kind = 'request'
  AND NOT EXISTS (
    SELECT 1 FROM jido_execution_waits AS r
    WHERE r.run_id = w.run_id AND r.wait_id = w.wait_id
      AND r.kind = 'resolution'
  )
ORDER BY e.next_wake_at
LIMIT 20
```

Read the values from a saved step in revision order.

```sql
SELECT e.execution_id, f.revision, f.step_name, f.value
FROM jido_executions AS e
JOIN jido_execution_facts AS f ON f.run_id = e.run_id
WHERE e.namespace = 'my-app/native' AND e.execution_id = 'invoice-7'
  AND e.execution_kind = 'direct' AND f.step_name IS NOT NULL
ORDER BY f.revision
```

The root shows the last saved progress. Use `Jido.Durable.status/2` for live
activity and `Jido.Durable.result/2` for the recovered result. A new worker
reads the checkpoint sequence and fact digests, then loads the values
needed for active work and open waits. JSON columns show ordinary values.
A private column preserves Elixir types and values that JSON cannot express.
Treat inputs, results, waits and tool outputs as sensitive. Direct SQL
edits can invalidate recovery. Byte Store exports omit these five tables.

An Agent receipt commits a Turn. Jido collects its execution rows after
terminal commit. A direct execution stays until `Jido.Durable.delete/2`
succeeds. Deleting the root removes all child rows for that run. Native
storage has no 1 MiB packed checkpoint limit. Use the [local benchmark](https://github.com/agentjido/jido/tree/main/test/perf/jido_durable)
to compare the three layouts with your database settings.

## Pack checkpoints for direct Durable executions

By default, Jido writes separate records for the facts, index and events.
For small checkpoints, you can store the changes from each checkpoint in
one new row. Set the layout on the persistence profile. Keep the repository
in the adapter options.

<!-- partial -->
```elixir
persistence = [
  store: {Jido.Persistence.Ecto, repo: MyApp.Repo},
  direct_execution_layout: :packed
]
```

Pass this list as the `:persistence` option of the instance. The setting
applies to new direct Durable executions. Existing executions keep their
stored layout after a restart or a change back to `:separate`. Agent
checkpoints and Flow Turns keep their usual formats. No migration is needed.

With the default Term codec, `Jido.Durable.start/4` checks for existing
checkpoints and a separate fact index in the same statement that inserts
the first packed row. Only a confirmed insert lets the new Worker use
that row and its write token without reading them back. The Worker can
use this handoff once. If the ID is in use, Jido checks the stored layout
and the original input before it continues. A pending deletion still
blocks the ID.

For a new chain of ten Actions with no waits, tools or retries,
`start/4` reads the committed checkpoints once to return the status.
A separate call to `Jido.Durable.result/2` reads them again. These two
reads count standalone `SELECT` statements. Each insert also checks
stored data.

Jido can save internal joins together with the next input binding when
you use the Term codec. It does this only when all possible next steps
are internal routing work. On compiled graphs with up to 128 vertices,
Jido gives ready joins priority over bindings at the same depth. This
keeps a binding from making an Action ready before its sibling joins run.
Larger graphs still prepare one candidate at a time and can need more
saves. Jido saves the prepared input before it runs an Action. It saves
the result before it starts the next component.

Use `:separate` if one checkpoint can exceed 1 MiB. The packed limit applies
to the changes in a single checkpoint before the outer compression and to
the final encoded row. If the joins and the next binding exceed the limit
together, the same Worker saves the joins first and the binding second.
Both writes must pass the same sequence checks before the Action starts.
The Worker keeps the original deadline and stops at the first unconfirmed
write. It never splits an Action result. An oversized individual checkpoint
still fails with `:packed_checkpoint_too_large`.
Jido does not switch layouts after a failure.

A running Worker checks the previous row's write token and the end of
the sequence in the same SQL statement that inserts the next row.
If a tool receipt takes that position, the Worker reads the new rows
and retries the save without repeating the Action or the tool.
The Worker rejects a changed predecessor, a gap or a competing workflow
checkpoint. If a reply is lost, a retry can confirm the original write
only if its position, token and bytes match. It never appends the same
events again.

Recovery reads the full sequence of rows. If only the graph was saved,
Jido supplies the initial input once. A missing intermediate row stops
recovery. Upgrade all readers of a shared store before you enable this
layout. Older versions cannot read packed rows.

After you save the result, call `Jido.Durable.delete/2` to remove a
completed or failed execution. Jido checks the stored layout. PostgreSQL
locks the first packed row during both append and delete. If an append
commits first, the delete includes the new row. If the delete commits
first, the append fails with a conflict. SQLite serializes writes and
uses one statement to delete the packed rows. Continue to run operations
for each execution ID on one node.

Two parallel tools can finish at the same time. If their receipts compete
for the same row, Jido retries the receipt write with the saved result.
Use an idempotency key for external effects. A process can stop after
the tool runs and before Jido confirms the receipt.

## Adapter options

| Option | Default | Meaning |
| --- | --- | --- |
| `:repo` | Required | A running Ecto repository with a supported SQL adapter |
| `:schema` | `Jido.Persistence.Ecto.Record` | The Ecto schema for the byte table |
| `:repo_options` | `[]` | A keyword list sent to each repository call, such as `:prefix` or `:timeout`. It cannot set `:on_conflict` or `:conflict_target` |

Any other option fails validation.

Persistence writes return a confirmed rejection when the caller is already
inside `Repo.transaction/2`. Jido cannot publish a durable commit that still
depends on an outer transaction. Reads are allowed in an outer transaction.

## Use another table or prefix

To use another table, add a schema with exactly the required fields, and pass the same table name to the migration helper:

<!-- partial -->
```elixir
defmodule MyApp.BillingAgentRecord do
  use Ecto.Schema

  @primary_key {:key, :binary, autogenerate: false}
  schema "billing_agent_records" do
    field :value, :binary
    field :write_token, :binary
  end
end

defmodule MyApp.Repo.Migrations.CreateBillingAgentRecords do
  use Ecto.Migration

  def up, do: Jido.Persistence.Ecto.Migration.up(version: 2, table: :billing_agent_records)
  def down, do: Jido.Persistence.Ecto.Migration.down(version: 2, table: :billing_agent_records)
end
```

Then select the schema in the adapter declaration:

<!-- partial -->
```elixir
{Jido.Persistence.Ecto, repo: MyApp.Repo, schema: MyApp.BillingAgentRecord}
```

A custom byte table named `billing_agent_records` uses
`billing_agent_records_agents` for Agent rows. Both use the same prefix.
A byte table named `jido` uses `jido_agent_rows`, so it cannot share
`jido_agents` with the default store. SQLite treats ASCII letters in table
names as case insensitive. Jido uses lowercase ASCII for its SQLite table names.

For PostgreSQL byte table names longer than 48 bytes, Jido uses a fixed-length
name so PostgreSQL can distinguish the table from its index. To find the
exact table name for a custom schema, call
`Jido.Persistence.Ecto.Agent.table_name(schema.__schema__(:source), repo.__adapter__())`.

The byte schema must have `:key` as its single binary primary key, binary `:value` and `:write_token` fields, and no other fields. The database must enforce `NOT NULL` on all three columns.

To use a database prefix, set it in both places. The prefix passed to the migration must match the one the adapter uses:

<!-- partial -->
```elixir
Jido.Persistence.Ecto.Migration.up(version: 2, prefix: "tenant_a")

{Jido.Persistence.Ecto, repo: MyApp.Repo, repo_options: [prefix: "tenant_a"]}
```

If the schema declares `@schema_prefix`, use the same prefix in
`:repo_options` or omit the repository prefix. Jido rejects a mismatch
because Ecto can read and write different tables in one statement.

## Keep the tables plain

For Agent and byte records, a conditional write is one statement. A create is one `INSERT` with `ON CONFLICT DO NOTHING`, and an update is one `UPDATE` filtered on the key and the prior write token for Agents, or the expected bytes for binary records. The affected-row count decides the result: `1` is `:ok`, and `0` is `{:error, :conflict}`.

Anything that changes that count breaks the write check:

- Give the repository role select, insert and update access to the Agent and byte tables. Give it delete access to the byte table.
- For native execution storage, grant select and insert on all five tables. Grant update and delete on the execution root.
- Do not add a trigger or rule that hides a row, suppresses a write, or changes `key`, `value`, or `write_token`.

Application tables can stay in the same database. Do not read or join `value` in application code. See [Storage Model](persistence-storage-model.md).

## Transactions

`Jido.AgentServer` writes from its own process, so its saves commit independently of any transaction you have open in another process.

Native execution writes reject an outer repository transaction.
A direct `Jido.Persistence.save_agent/3` call runs in the calling process. It
returns `{:error, {:rejected, :ecto_outer_transaction}}` when that process is
already inside `Repo.transaction/2`. Run the persistence write outside the
outer transaction.

## Failures

Both revision columns use signed 64-bit integers. A revision above
9,223,372,036,854,775,807 returns `{:error, {:rejected, :revision_out_of_range}}`
before any write.

| Situation | Result |
| --- | --- |
| Invalid `:repo`, `:schema`, or `:repo_options` | `{:error, {:invalid_persistence_options, Jido.Persistence.Ecto, reason}}` |
| Unsupported Ecto adapter | The same error, with a reason that names the adapter |
| Read fails, including a missing table | `{:error, {:ecto, exception_module, message}}` |
| A write to a missing table or column on SQLite or Postgres | `{:error, {:rejected, {:ecto, exception_module, message}}}` |
| Any other database or connection failure during a write | `{:error, {:indeterminate, {:ecto, exception_module, message}}}` |

Validation checks configuration only. It does not query the database, so a missing table appears on the first read or write. A persistent Agent then fails during startup, and `Jido.AgentServer.await_ready/2` returns `{:error, reason}`.

Other than a missing table or column, a failed write is uncertain even when the database seems to have rejected it, because the connection can drop after a commit. The runtime stops the activation and a new one reads the stored row. See Recovery Limits.

## Related

- [Storage Model](persistence-storage-model.md): the records in these tables.
- [Production Setup](../operations/production-configuration.md): instance and supervision setup.
- Continuation Storage: durable Flows add more rows per Turn.
