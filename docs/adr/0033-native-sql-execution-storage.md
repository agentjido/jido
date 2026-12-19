# ADR 0033 Store Durable executions in native SQL tables

- Status: Proposed
- Date: 2026-12-19

## Context

Operators need to find a waiting execution, check a step value and see when
a timer is due. The Ecto byte table holds separate records or packed
checkpoints. An operator needs the Jido codec to interpret those values.
[ADR 0032](0032-native-sql-agent-storage.md) moved the Agent record into SQL
but left execution data in the byte table.

## Decision

Offer `execution_layout: :native` for a fresh Ecto namespace. Pin the format
in the namespace manifest. Use the version 3 migration on PostgreSQL and
SQLite. Keep the binary formats as the default. Keep their read paths.

- Use one root row per execution key. Generate a new run ID on each start
  after deletion. Store the input, recovery metadata and last saved status.
- In one transaction, match the key, run ID, revision and write token.
  Advance the root and insert the ordered event batch, facts and wait
  records. A conflict or failed insert rolls back the transaction. Confirm a
  lost reply only when the same batch is still at the head of this run.
- Store each tool receipt by run and slot. Verify the call on replay.
  Do not run user code inside a database transaction.
- Restore the graph from the checkpoint history. Check the batch sequence
  and fact digests. Load the values needed for active work and open waits.
  Preserve Elixir types with private recovery data. The SQL result and status
  summarize the last checkpoint. Recovery uses the graph.
- Keep the Agent receipt as the Turn commit point. Keep wakes and manifests
  in the byte store. Enforce Mesh grants at the authority.
- Delete a run conditionally and cascade to its child rows. Keep the current
  retention rules for terminal Turns and direct executions.

## Consequences

SQL queries can inspect progress without running an Agent. Restrict access
to input, result, fact, wait and tool data. Only Jido writes these tables.
Native storage adds transaction and index costs. The checkpoint log grows
with history. The layout has no packed 1 MiB limit. Database and codec
limits still apply.

The migration creates tables without converting existing executions. A
namespace cannot switch formats in place. Applications can finish work
in the old namespace and start new work in a new namespace. Prior readers
cannot open a native namespace. Upgrade all participants together.

## References

- [Ecto setup and queries](../../guides/storage/ecto-persistence.md)
- [Execution storage contract](../../test/contracts/jido.persistence/execution_backend.obligations.md)
- [Recovery tests](../../test/jido/persistence/native_execution_test.exs)
- [PostgreSQL concurrency tests](../../test/external/postgres/postgres_test.exs)
- [Local benchmark](../../test/perf/jido_durable/README.md)
