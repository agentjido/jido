# Ecto Storage

This guide stores Jido records in a SQL table through your application's Ecto repository. Use it when you already run PostgreSQL, or SQLite for a single node.

`Jido.Persistence.Ecto` supports the PostgreSQL and SQLite Ecto adapters only.
It stores codec bytes in one table, one row per storage key. Your application
owns the repository, database, and migration. Use the opt-in JSON codec when
you need to inspect the value column directly.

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

## Create the table

The adapter does not run migrations. Generate a migration in your application and call the versioned helper:

<!-- partial -->
```elixir
defmodule MyApp.Repo.Migrations.CreateJidoPersistenceRecords do
  use Ecto.Migration

  def up, do: Jido.Persistence.Ecto.Migration.up(version: 1)
  def down, do: Jido.Persistence.Ecto.Migration.down(version: 1)
end
```

Always pin `:version`. Without it the helper uses the latest version, and a later Jido release could change what an old migration does. `Jido.Persistence.Ecto.Migration.current_version/0` returns the latest version, which is `1` today.

Version 1 creates `jido_persistence_records` with three binary, non-null columns:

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
| `:schema` | `Jido.Persistence.Ecto.Record` | The Ecto schema for the table |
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

  def up, do: Jido.Persistence.Ecto.Migration.up(version: 1, table: :billing_agent_records)
  def down, do: Jido.Persistence.Ecto.Migration.down(version: 1, table: :billing_agent_records)
end
```

Then select the schema in the adapter declaration:

<!-- partial -->
```elixir
{Jido.Persistence.Ecto, repo: MyApp.Repo, schema: MyApp.BillingAgentRecord}
```

The schema must have `:key` as its single binary primary key, binary `:value` and `:write_token` fields, and no other fields. The database must enforce `NOT NULL` on all three columns.

To use a database prefix, set it in both places. The prefix passed to the migration must match the one the adapter uses:

<!-- partial -->
```elixir
Jido.Persistence.Ecto.Migration.up(version: 1, prefix: "tenant_a")

{Jido.Persistence.Ecto, repo: MyApp.Repo, repo_options: [prefix: "tenant_a"]}
```

If the schema declares `@schema_prefix`, use the same prefix in
`:repo_options` or omit the repository prefix. Jido rejects a mismatch
because Ecto can read and write different tables in one statement.

## Keep the table plain

A conditional write is one statement. A create is one `INSERT` with `ON CONFLICT DO NOTHING`, and an update is one `UPDATE` filtered on the key and the expected bytes. The affected-row count decides the result: `1` is `:ok`, and `0` is `{:error, :conflict}`.

Anything that changes that count breaks the write check:

- Give the repository's role direct select, insert, update, and delete access to the table.
- Do not add a trigger or rule that hides a row, suppresses a write, or changes `key`, `value`, or `write_token`.

Application tables can stay in the same database. Do not read or join `value` in application code. See [Storage Model](persistence-storage-model.md).

## Transactions

`Jido.AgentServer` writes from its own process, so its saves commit independently of any transaction you have open in another process.

A direct `Jido.Persistence.save_agent/3` call runs in the calling process. It
returns `{:error, {:rejected, :ecto_outer_transaction}}` when that process is
already inside `Repo.transaction/2`. Run the persistence write outside the
outer transaction.

## Failures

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

- [Storage Model](persistence-storage-model.md): the records in this table.
- [Production Setup](../operations/production-configuration.md): instance and supervision setup.
- Continuation Storage: durable Flows add more rows per Turn.
