---
modules:
  - Jido.Durable
  - Jido.Durable.Discovery
  - Jido.Durable.Inspection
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
  Reject oversized checkpoint records before writing them.
- **why:** One insert per checkpoint reduces Store writes and keeps partial
  checkpoints out of recovery reads.
- **kind:** ordering
- **status:** active

### jido.durable.I7 — Committed execution inspection

- **scope:** `Jido.Durable.inspect_execution/2`
- **must:** Read a committed revision, confirmed root component paths and open
  waits without mutation. Keep accepted inputs separate from saved decisions.
  Omit payloads and match values. On a definition mismatch, limit inspection
  to saved identity, revision and compatibility. Keep resume blocked.
- **why:** A new observer must be able to explain recovery without a trace.
- **kind:** functional
- **status:** active

### jido.durable.I8 — Namespace-scoped execution discovery

- **scope:** `Jido.Durable.list_executions/2`
- **must:** Bound each page to direct executions in the instance namespace.
  Keep ready work and pending deadlines visible independently. Exclude
  resolved waits from open work. Report unsupported storage explicitly.
- **why:** A host must find stored work after it loses its process state.
- **kind:** functional
- **status:** active

### jido.durable.I9 — Optional component budget

- **scope:** `max_components` on direct start, resume and signal operations
- **must:** Stop after the requested number of root components. Confirm the
  checkpoint before reporting progress. Do not admit the next component on a
  failed save. Exclude internal routing and retain the default unlimited mode.
- **why:** A debugger must step through the original Flow without extra waits.
- **kind:** ordering
- **status:** active
