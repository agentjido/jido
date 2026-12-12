# ADR 0028 — Bound the history admitted to a ReAct Turn

- Status: Proposed
- Date: 2026-12-12

## Context

Model context limits apply after Jido starts a Flow. A full Session still
enters validation, Flow execution and durable checkpoints on every request.
The repeated work can grow with conversation age even when the model sees
the same number of messages.

## Decision

Keep the full transcript in the caller's archive. Let
`Jido.AI.Thread.Projection.window/2` build a caller-owned Session from an
indexed stream of completed replies. Use the same exchange and size rules
as model projection. Cap the encoded Session separately. Return an error
if the selected history cannot fit. Preserve source entry IDs and outcomes.

Applications own archive isolation, retention, recall access, sequencing
and reconciliation. Store the exact committed entries before acknowledging
a durable result. An unresolved submission blocks the next request for
that conversation. If a review starts a successor Turn, the caller
uses the existing chain ID to find the result. Acknowledgement still
requires the exact terminal ID. Tool providers need their own duplicate effect controls.

## Consequences

For fixed request limits, the number of history reads per warm Turn is
bounded. The archive grows with the new data. An application can still
request a full read for export or recovery. Agent-owned Sessions and Jido
checkpoint formats stay unchanged.

Moving this index into Agent state would require a durable history reference,
a restore contract and a migration. Keeping the index in the application
lets a caller adopt the feature one new conversation at a time.

## References

- [Projection and adoption guide](../../guides/ai/thread-projection.md#run-a-long-conversation)
- [Durable conversation example](../../examples/20_context_and_memory_flows/20_05_long_running_agent/README.md)
- [Measurement and comparison](../../test/perf/jido_ai/README.md#durable-conversations)
