# ADR 0027 — Keep the cost of a Flow step independent of Flow size

- Status: Proposed
- Date: 2026-12-11
- Last reviewed: 2026-12-12

## Context

The run time of a Flow grew with the square of its step count. A 320-step
chain took 1.5 seconds for an immediate run. A 160-step chain took 8.3
seconds for a durable run. Two Jido choices caused part of this growth.

The Flow Output node joined every component, because each component
delivered its effects to the Output node as a join binding. The join width
grew with the Flow, and Runic reads every join parent on each arrival.

Before each node of a durable Flow, `Jido.Durable.Runtime.advance/3` read
the whole workflow from the Runic Worker. It checked every fact for portable
data and looked for a saved halt. The read copies the workflow to the
caller, and the copy does not keep shared terms. A 160-step workflow of
2.7 MB became a 14 MB message on every step.

## Decision

Join the Output node on the Flow input, the components that its output
expression reads, and the terminal components. Each component records its
effects in the metadata of its result fact. The Output node reads the
effects from those facts when Runic prepares it. A fact reference keeps its
metadata, so this works after a durable restore. A workflow saved in the
older shape still delivers effects as bindings, and the Output node keeps
reading them until no such execution can resume.

Write the first event batch of a new execution as
`{:jido_execution_batch, 2, events}`. An older reader requires a list
and rejects this graph before replay. The batch itself carries the version
because a crash can prevent the batch count from reaching storage.
Existing executions keep their first batch. New readers accept both
formats. Upgrade all readers before starting new executions. To roll back,
drain the new executions or leave a compatible reader available.

When parallel tools save receipts in the packed layout, each writer reads
the rows that won a conflict and retries only the receipt write. Keep the
tool result in memory until the receipt commits. Never retry an arbitrary
checkpoint callback after a conflict.

Check portable data where a fact value is saved.
`Jido.Persistence.ContinuationStore` rejects a value that
`Jido.Codec.Term` does not accept, before it writes the value. Runic saves
every fact value before it appends the batch that names the fact, so a
rejected value fails the checkpoint and the Flow cannot go on from it.
`advance/3` confirms the checkpoint and takes the next step. It does not
read the workflow.

Report a saved halt once, when the execution opens.
`Jido.Durable.Runtime.open/5` returns `{:halted, worker, id}` when the
restored workflow already holds a halting failure, and the caller settles
the execution without a step. A halt that happens later stops admission in
the Runic Worker that ran the node, and `advance/3` reports it as complete.

Require [Runic 0.1.0-alpha.14](https://hex.pm/packages/runic/0.1.0-alpha.14)
or a compatible later version. Set `prepare_one: true` for manual steps.
[Runic PR 56](https://github.com/zblanco/runic/pull/56) added this option
so the Worker can prepare one ready activation per step. Each checkpoint
still persists the event delta before the next step. An execution query
still reports live progress.

Keep the first fact digest and up to 16 recent digests in the registration.
When a digest is absent, compare the stored fact with the requested value
before using a reference. Only check Join contributions if a recipe would
be smaller than the full value.

Keep at most 16 new fact keys in the current index page. Seal a full page
under a deterministic key before the conditional update of the head. A
second writer must find the same page contents. On retry, an existing fact
only needs a value check because its key was reserved before publication.
A reservation without a fact is insufficient to confirm a reference.

Collection deletes the facts in the current page before it replaces the
head with the previous page. After a crash, the head still identifies the
remaining work. Recovery and inspection fail if a required page is missing.

During Worker recovery, resolve input facts for pending dispatches.
Keep completed lifecycle values as references. A request for the full
event stream still returns the values. With separate Term records and
no tool payload catalogue, remember up to 16 digests for binary values
larger than 64 KiB. A reference can point only to a committed full fact
in the same execution. Verify the source digest on read. A miss writes
the value again. The cache keeps no payload bytes.

For direct Durable executions, support an optional
[packed Ecto layout](../../guides/storage/ecto-persistence.md#pack-checkpoints-for-direct-durable-executions).
Insert the changed keys and deletions at the next ordinal in one row.
The first row reserves the execution ID for its layout. A Worker keeps
its committed view and reads later rows before each append. It advances
its cursor only after the insert succeeds. An insert conflict leaves the
previous checkpoint intact. A new owner rebuilds the view from storage.

Resolve Map parameters as the caller admits each item. Pass the resolved
parameters and coordinates to the task. Keep the collection and the
resolver in the caller. Capturing them in a task copies the complete
input for each item. The same admission limit and failure order apply.

## Consequences

- An immediate 320-step chain needs 681 ms instead of 1,520 ms. A durable
  160-step chain needs 4.6 seconds instead of 8.3 seconds. In an earlier
  test with the Runic PR 56 branch, the same runs took 71 ms and 0.85 seconds.
- A component's effects are stored in its fact metadata and again in the
  Output fact metadata.
- A checkpoint that rejects a value can leave the valid fact rows that came
  before it in the same save. No event batch names them. The store already
  accepts such rows after a crash between the value writes and the append.
- A durable caller must handle `{:halted, worker, id}` from `open/5`.
- Readers accept versions 1 and 2 of the fact index. A version 3 head
  names sealed pages. Upgrade all readers before a writer creates a paged
  index. The older reader cannot load it. The namespace manifest does not
  detect this internal format difference.
- An old, oversized index can become one large sealed page on its next
  append. Subsequent pages use the new bound.
- The index limits entries per append. Recovery still reads the full index
  and event history. A digest cache miss can add an individual value read.
  Tool receipts and their payload catalogues have separate costs.
- Earlier readers also cannot load binary references to other facts or
  packed checkpoints. Upgrade the entire shared store fleet together.
- Binary references save writes at the cost of checking digests and
  reading the source on demand. A packed Worker holds the current record
  map in memory. Cold recovery and result queries read every packed row.
  Keep the separate layout for checkpoints larger than 1 MiB.
- Measure growth with the [Flow cost benchmark](../../test/perf/jido_exec/README.md).
  The target is a reductions exponent of at most 1.1 over 16 to 256 steps
  for immediate and durable chains and wide Flows. CI checks all 16
  doublings. Measure bytes separately.
