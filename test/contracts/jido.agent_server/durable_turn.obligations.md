---
modules:
  - Jido.Durable.Continuation
  - Jido.Persistence.ContinuationStore
  - Jido.Persistence.ContinuationStore.BinaryDictionary
  - Jido.Persistence.ContinuationStore.FactIndex
  - Jido.Persistence.ContinuationStore.JoinCompletedRef
  - Jido.Persistence.ContinuationStore.Packed
  - Jido.Persistence.ContinuationStore.Replay
  - Jido.Persistence.ContinuationStore.SharedToolPayload
  - Jido.Persistence.ContinuationStore.ToolPayload
  - Jido.Persistence.ContinuationStore.ToolReceipt
---

## Purpose

Protect persistent Flow progress inside one AgentServer Turn. This component
owns Runic workflow checkpoints, wait input receipts, and recovery of that
execution. The private AgentServer continuation owns the portable saved Turn
value. This component does not own Agent record formats, general Agent commits,
transient Turn execution, or post-commit effects.

The public boundary is `Jido.AgentServer.deliver_wait/4` together with the
existing AgentServer Turn, status, and cancellation APIs. Live durable Turn
policy is internal to `Jido.AgentServer.Lifecycle`. Workflow bytes belong to
`Jido.Persistence.ContinuationStore`. Flow and wait definition belong to
`Jido.Flow`. Portable wait data belongs to `Jido.Exec.Wait`; this component
adds no DSL.

## Obligations

### jido.agent_server.durable_turn.I1 — Saved Flow acceptance

- **scope:** persistent Flow Turn admission
- **must:** Before the first Action starts, validate Flow input and save one prepared execution record. Then save one portable running Agent receipt with the stable Turn ID, original and admitted Signals, prepared Plugin input, safe context, Flow definition fingerprint, and absolute expiry. The Agent record is the commit point. A rejected or uncertain preparation or acceptance save starts no Action and closes durable authority.
- **why:** Recovery needs a confirmed description of the accepted Flow before work starts.
- **kind:** ordering
- **status:** active

### jido.agent_server.durable_turn.I2 — Isolated execution checkpoint

- **scope:** durable workflow checkpoint storage. The binary layout owns the fact manifest, dictionaries and tail repair. The native layout uses the conditional SQL transaction and immutable rows in [the execution backend contract](../jido.persistence/execution_backend.obligations.md).
- **must:** Derive execution identity from instance namespace, partition, Agent ID, and Turn ID. Append each ordered Runic event batch once behind a conditional batch count. Version the first batch of a new execution so a reader that requires effect bindings rejects the graph before replay. Continue to read earlier list batches. Reject unknown batch versions. Uncompressed Term batches may store repeated identities in a batch-local dictionary and restore the exact event bytes. Uncompressed Term facts may store repeated identities and large binaries in a fact-local dictionary. Term facts can reuse a large binary from a complete fact in the same execution. Verify the source digest and reject missing, corrupt or indirect sources. Store each produced fact and Join completion result under that execution identity. A Join result may store its ordered contribution references when each exact value is already saved. Rebuild the original list on recovery and inspection. Reject missing or cyclic Join references. Verify the value digest on recovery. A runnable completion may reference an already stored fact in the same batch. A runnable dispatch may reference a previously saved fact with the same occurrence and value. Explicit streaming restores full dispatch and completion events. Worker recovery resolves pending dispatch inputs and leaves completed lifecycle values as references. An index entry alone does not confirm a saved fact. For the Term codec, fact and event records may reference confirmed tool bytes in the current Turn receipt and request and conversation bytes in the confirmed preparation. A later AI Turn saves the tool data it needs in its own preparation. The preparation cannot reference itself. Collect the current receipt and preparation with the execution. Read earlier records that use shared payload keys. Restore the original terms before replay and reject missing or invalid payloads. The Term codec writes execution records without compression by default. The instance may opt in to compression. Both settings read either encoding. Replay stored facts as references and load only the facts that Runic marks as needed for the active frontier and pending reactions, plus the input fact of each open Jido wait. Fail recovery if a required fact cannot load. Keep a fact manifest for collection. Seal full pages before replacing the head. Recover interrupted writes and retry collection without scanning the store. Compact Runic occurrence keys in the manifest and preserve older manifests and other keys. Recover a stored tail batch if its count update was interrupted. Reject a decoded batch that is not a nonempty proper list with an invalid checkpoint error before replay or batch count repair. Reject corrupt records, isolate identities, and prevent cleanup by an old owner from removing a replacement owner's registration.
- **why:** Each durable Flow needs one fenced checkpoint authority.
- **kind:** persisted-format
- **status:** active

### jido.agent_server.durable_turn.I3 — Compatible recovery input

- **scope:** restore of a running durable Flow Turn
- **must:** Rebuild preparation from the saved Agent, Signals, safe context, Plugin input, Turn ID, and absolute expiry. Require the saved Flow fingerprint to match the loaded definition. Fail on missing, corrupt, or incompatible execution data and do not start a new Flow as a fallback.
- **why:** Recovery must continue the accepted execution, not create different work.
- **kind:** ordering
- **status:** active

### jido.agent_server.durable_turn.I4 — Confirmed graph progress

- **scope:** durable Flow node execution
- **must:** Validate portable Flow facts and confirm the current workflow checkpoint before dispatching the next node. Stop durable authority on rejection, conflict, invalid data, task loss, or uncertain write. Recovery can repeat unconfirmed work but must not repeat work before the last confirmed checkpoint.
- **why:** A downstream Action must never start from progress that storage did not confirm.
- **kind:** ordering
- **status:** retired

### jido.agent_server.durable_turn.I5 — Execution recovery and ownership

- **scope:** AgentServer, activation, or Runic Worker replacement
- **must:** Resume the same execution identity and Turn after owned runtime loss. Rebuild or resume one owned Runic Worker from the confirmed checkpoint, keep the committed Agent unchanged until Flow completion, and clean the Worker before later Turn work. Do not reconstruct a lost caller reply.
- **why:** Runtime replacement must not create a second execution or a second commit.
- **kind:** ordering
- **status:** retired

### jido.agent_server.durable_turn.I6 — Saved wait suspension

- **scope:** a durable Flow with open waits
- **must:** Confirm Flow progress and prepare every timed wake before saving the Agent receipt that exposes a pending wait. The Agent record is the commit point. Then suspend and release the Runic Worker. Keep the Turn active, committed reads available, and later Turns queued. Restore the same waits after hibernation or runtime loss without rerunning confirmed Actions. An unmatched prepared wake is a safe orphan; a committed timed wait cannot lack its prepared wake.
- **why:** Waiting must consume no Worker while retaining exact durable progress.
- **kind:** ordering
- **status:** retired

### jido.agent_server.durable_turn.I7 — Durable wait input

- **scope:** `Jido.AgentServer.deliver_wait/4`
- **must:** Accept a Signal only for an open wait of a suspended durable Flow. Require an exact portable input shape, matching wait and event, and no more than 1024 saved input receipts. Save acceptance before acknowledgement. Treat an equal Signal ID retry as inert and reject a conflicting reuse of that ID.
- **why:** A caller must be able to retry an uncertain wait delivery without duplicate input.
- **kind:** ordering
- **status:** active

### jido.agent_server.durable_turn.I8 — Wait resolution and time

- **scope:** saved wait input and timer resolution
- **must:** Save wait resolution before downstream work starts. Preserve accepted input across recovery when its acknowledgement or resolution save is lost. Order receipts by saved acceptance order even if the wall clock moves backward. Keep saved absolute wait deadlines and use bounded timer intervals without resetting them.
- **why:** External input and time must cross one durable resolution boundary.
- **kind:** ordering
- **status:** active

### jido.agent_server.durable_turn.I9 — Terminal Flow receipt and collection

- **scope:** durable Flow completion and failure
- **must:** Save completed, failed, or cancelled Turn status with the complete Agent revision before a terminal reply or later Turn starts. Commit a successful Flow once. Preserve Agent state on failure. Restore a confirmed completion without rerunning Actions, Plugin commit hooks, or returned Directives. Delete the separate execution checkpoint only after the terminal Agent revision is durable. Keep the indexes until their execution records are deleted. Preserve unfinished collection IDs in later Agent checkpoints. On activation, retry collection in a supervised task outside the Agent readiness deadline. A later successful Agent save can remove confirmed IDs. A failed physical delete must not change the terminal Turn result. A settled direct Flow stores its Turn ID, status, and expiry, and preserves any required wait retry receipt or unacknowledged terminal result. It drops the original admission data. Earlier full terminal receipts remain readable.
- **why:** Terminal recovery must distinguish completed work from work that still needs execution.
- **kind:** ordering
- **status:** active

### jido.agent_server.durable_turn.I10 — Abort and expiry closure

- **scope:** cancellation and timeout of a durable Flow
- **must:** Stop owned startup or Worker work, confirm cleanup, and save a terminal receipt before opening later admission. Reject late wait input. Preserve the first abort result. On restore, apply the saved absolute Turn expiry and do not grant a new timeout budget.
- **why:** Aborted durable work must not continue or revive with more time.
- **kind:** ordering
- **status:** retired

### jido.agent_server.durable_turn.I11 — Durable capability and public boundary

- **scope:** durable and transient Flow execution; `Jido.AgentServer.deliver_wait/4`
- **must:** Keep wait delivery on the documented AgentServer API with a `Jido.Exec.Wait` ID, a Signal, and a validated caller timeout. Keep durable-turn coordination modules internal and add no core DSL. Enable workflow recovery and waits only when persistence is configured. Reject waits on ordinary AgentServer execution before Actions start and reject caller attempts to supply internal durable-host context. Do not restore an interrupted transient Flow or save execution graphs for ordinary Action Turns.
- **why:** Durable behavior must be explicit and must not be created by input data.
- **kind:** functional
- **status:** active
