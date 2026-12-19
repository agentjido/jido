---
modules:
  - Jido.Persistence.ContinuationStore.Native
  - Jido.Persistence.ContinuationStore.NativeBatch
  - Jido.Persistence.ContinuationStore.Replay
  - Jido.Persistence.Ecto.Execution
  - Jido.Persistence.Ecto.ExecutionCheckpoint
  - Jido.Persistence.Ecto.ExecutionFact
  - Jido.Persistence.Ecto.ExecutionWait
  - Jido.Persistence.Ecto.ExecutionToolReceipt
  - Jido.Persistence.Ecto.ExecutionRow
  - Jido.Persistence.Ecto.Executions
---

## Purpose

Protect native SQL storage for direct Durable executions and Agent Flow Turns.
The Durable and AgentServer contracts own execution behavior. The Agent
receipt remains the commit point of a Turn. Both formats use the same
replay code. The [Durable Turn contract](../jido.agent_server/durable_turn.obligations.md)
describes the fact manifest and tail repair for binary records. SQL uses
one transaction and immutable rows for each batch.

## Obligations

### jido.persistence.execution_backend.I1 — One execution format per namespace

- **scope:** Ecto migration, profile, namespace manifest and Mesh gateway
- **must:** Keep binary storage as the default. Require version 3 tables before a new namespace can select native storage. Isolate each SQL store and execution identity. Deny access from an unauthorized Mesh peer. Keep the SQL repository at the authority. Write no binary copy of a native execution.
- **why:** A reader must find one execution history after a restart.
- **kind:** persisted-format
- **status:** active

### jido.persistence.execution_backend.I2 — Conditional SQL progress

- **scope:** execution root, checkpoint append, receipt insert and deletion
- **must:** Use a new run ID for each lifetime of an execution. Commit a checkpoint with its facts, wait rows and progress in one transaction. Match the run, revision and write token. Reject an outer transaction. Confirm an uncertain append only if the same write is current. Delete only the selected generation and its children.
- **why:** An interrupted or stale write must not publish a partial graph or delete a replacement.
- **kind:** ordering
- **status:** active

### jido.persistence.execution_backend.I3 — Lossless replay

- **scope:** SQL data, event replay, wait input and tool receipt
- **must:** Preserve the original Elixir terms and validate the immutable checkpoint sequence. Reject missing rows and damaged values when loaded. Load only required facts for recovery. Restore lifecycle values for explicit inspection. Preserve accepted Signal identities and replay a confirmed tool result only for the same call.
- **why:** A restart must resume the last confirmed work without repeating an accepted input or a confirmed tool call.
- **kind:** persisted-format
- **status:** active
