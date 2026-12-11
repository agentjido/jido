# ADR 0027 — Keep the cost of a Flow step independent of Flow size

- Status: Proposed
- Date: 2026-12-11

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

## Consequences

- An immediate 320-step chain needs 681 ms instead of 1,520 ms. A durable
  160-step chain needs 4.6 seconds instead of 8.3 seconds. With the
  proposed Runic change, the same runs need 71 ms and 0.85 seconds.
- A component's effects are stored in its fact metadata and again in the
  Output fact metadata.
- A checkpoint that rejects a value can leave the valid fact rows that came
  before it in the same save. No event batch names them. The store already
  accepts such rows after a crash between the value writes and the append.
- A durable caller must handle `{:halted, worker, id}` from `open/5`.
- Three per-step costs still grow with the Flow: Runic prepares and
  observes every pending join on each manual step, the store copies its
  registration entry for each saved fact, and the store rewrites the fact
  index for each new fact.
