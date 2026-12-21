# ADR 0039 Check prepared structured requests on replay

Status — Proposed, 2026-12-21

## Context

A fixture indexed only by participant and round can supply the same
vote after the application changes the prompt. A sequential fixture
also depends on which concurrent task finishes first.

## Decision

Opt in at the structured inference call. Match a unique attempt ID and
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
