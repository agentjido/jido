---
modules:
  - Jido.Durable
  - Jido.Durable.Operation
  - Jido.Durable.Ref
  - Jido.Durable.Status
---

## Purpose

Run and inspect a persisted Flow through its portable execution reference.
This contract covers the direct API. AgentServer owns admission for its Turns.

## Obligations

### jido.durable.I1 — Exclusive operation ownership

- **scope:** `Jido.Durable.start/4`, `resume/3`, and `signal/5`
- **must:** Admit one direct operation per reference at a time within a Jido
  instance. Return `{:error, :execution_busy}` to competing calls before changing
  the checkpoint or interrupting active work. Keep other references independent.
  Release the operation's runtime registration when it returns or unwinds, and
  keep the stored checkpoint available for a later operation.
  Release admission when the owner exits so another caller can recover.
- **why:** Replacing a live operation can repeat an Action.
- **kind:** ordering
- **status:** active

### jido.durable.I2 — Operation deadline

- **scope:** the direct operation timeout and worker lifecycle
- **must:** Use one monotonic budget across progress notifications. Stop owned
  work before returning a retryable timeout. Resume from the last confirmed
  checkpoint, and make stale progress notifications inert.
- **why:** Callers must be able to retry without leaving an abandoned worker.
- **kind:** ordering
- **status:** active

### jido.durable.I3 — Ready work with open waits

- **scope:** `Jido.Durable.status/2`
- **must:** Report inactive runnable work as `:ready` even when the checkpoint
  has an open wait. Keep pending waits and their next wake time available.
- **why:** A host can resume ready work before the next timer expires.
- **kind:** functional
- **status:** active

### jido.durable.I4 — Read-only checkpoint projections

- **scope:** `Jido.Durable.status/2` and `result/2`
- **must:** Read the last confirmed checkpoint without changing continuation
  registration or checkpoint records. Preserve missing-reference errors,
  live status, and the stored execution result.
- **why:** A caller can inspect a live execution without taking its storage
  authority.
- **kind:** functional
- **status:** active

### jido.durable.I5 — Explicit terminal cleanup

- **scope:** `Jido.Durable.delete/2`
- **must:** Admit deletion under the same operation lock. Allow any caller to
  delete a completed or failed execution. Preserve all other executions.
  Permit a retry after interrupted cleanup. Report a missing run as `:not_found`.
- **why:** Hosts must be able to reclaim storage after they save the result.
- **kind:** functional
- **status:** active

### jido.durable.I6 — Atomic packed checkpoints

- **scope:** Direct execution with the optional packed persistence layout
- **must:** Commit each packed checkpoint and its facts together. Keep each
  execution readable in its stored layout. Preserve results, wait retry
  receipts, and the last confirmed checkpoint when the operation owner exits.
  When parallel tool receipts compete for a row, retry only the receipt
  write with the completed result. Check the call signature on replay.
  Admit the initial input once if recovery finds only the saved graph.
  Confirm a lost checkpoint reply only against the same write and bytes
  at the original position. Never append its events a second time.
  A worker may retry a checkpoint after competing tool receipts. Reject
  a changed predecessor, a gap, or a competing workflow batch.
  Group only replayable internal joins. Save each binding before authored
  work and each Action result before the next component. Reject oversized
  checkpoint records before writing them. If joins and a binding exceed
  the limit together, save them separately with the same predecessor
  checks and operation deadline. Stop at the first unconfirmed write.
  Never split an Action result or retry an indeterminate write this way.
- **why:** One insert per checkpoint reduces Store writes and keeps partial
  checkpoints out of recovery reads.
- **kind:** ordering
- **status:** active
