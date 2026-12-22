# ADR 0039 Check prepared structured requests on replay

Status — Proposed, 2026-12-21

## Context

A fixture indexed only by participant and round can supply the same
vote after the application changes the prompt. A sequential fixture
also depends on which concurrent task finishes first.

## Decision

Use the optional `Jido.Plugin.InferenceRecording` at the same inference
boundary as the budget Plugin. The budget wraps the recording operation
so retries and replay use the same permits as the original attempts.
Keep the local session in execution context. Require it when the Agent
declares this Plugin. A standalone Flow can bind the same session directly.

For ReAct text requests, add the model call number to the logical ID.
Exclude generated Thread references, timestamps, telemetry and remaining
timeouts from text matching. Preserve message contents and sequence.
Reject streams and tool responses. Support a truncated answer followed by
a repair. Structured Actions use an explicit ID for each attempt.

Match a unique attempt ID and
digests of the prepared request and wire schema. Use the existing
context identity projection. Reserve an ID once, outside the provider
call. Reuse ordinary output validation after reading the stored reply.

## Consequences

Independent callers can finish in any order. A missing entry or changed
request stops replay. The host owns the lifetime and storage of the
fixture. Response objects remain private. Store only selected usage
counters, reporting flags and known provider error categories. A zero
with a missing measurement stays unreported. Recording requires an
explicit session.

See [the offline walkthrough](../../guides/ai/inference-clients.md#record-a-synthetic-call-and-replay-it)
and [the boundary tests](../../test/jido/ai/model_execution/recording_test.exs).
