# ADR 0034: Use committed component boundaries for direct Flow debugging

- Status: Proposed
- Date: 2026-12-19

## Context

An Action can finish before the runtime saves its output. A wait can resolve
without any Action event. After a restart the original observer can be gone.
Inserting a wait for each debugger stop changes the Flow definition.

## Decision

Use the existing direct execution checkpoint as the source of confirmed
progress. Read the graph at its saved revision and expose a small projection.
Return only the saved header on a definition mismatch. Use an optional
per-operation component limit to stop before further authored work.
Keep persistence queries for discovery separate from the read of a known run.

## Consequences

The debugger needs no new journal or document version. Reading one execution
can require graph rehydration. The view gives a set of saved outputs and
wait decisions. It cannot reconstruct every attempt or certify an external
effect. Native SQL supports discovery. Hosts with other stores retain their
own references. Each host remains responsible for authorization and scheduling.

## References

- [Direct Durable API](../../lib/jido/durable.ex)
- [Native execution storage](0033-native-sql-execution-storage.md)
- [Debugging obligations](../../test/contracts/jido.durable/debugging.obligations.md)
- [Direct execution obligations](../../test/contracts/jido/durable.obligations.md)
