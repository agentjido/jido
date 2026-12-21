# ADR 0036 Compile built Flow values as loop bodies

Status — Proposed, 2026-12-21

## Context

A discussion has a loop over rounds and an ordered fold over speakers.
If an Action starts another execution to implement the fold, the outer
graph cannot show the speaking steps or their failure paths.

## Decision

Accept a built Flow as the call target of Reduce or Iterate. Validate
each body as a nested definition. Compile it once as a child workflow
and use the existing nested execution rules. Keep a module reference
for module calls. Store a built target as a nested Flow document in the
same field. Include its semantic digest in its parent's identity.

## Consequences

Existing stored module targets keep their representation. Readers must
support built targets before a writer stores a loop that uses one. A
caller can inspect both bodies without loading executable code. Each
body has its own input and result scope. Waits and handoffs still need
a root execution.

## References

- [Runtime data guide](../../guides/flow-data/authoring-runtime-data.md)
- [Loop execution checks](../../test/jido/exec/loop_flow_test.exs)
