# ADR 0043 Commit a Plugin change and a terminal checkpoint together

- Status: Proposed
- Date: 2026-12-27

## Context

An external state owner can reject a stale update. Writing before or after
the checkpoint leaves a crash window where only one write is visible.

## Decision

Keep [one owner per field](0019-one-owner-for-agent-state-fields.md).
Allow the terminal approval callback to read the validated candidate and
return a transient change. Only the configured [Store](../../lib/jido/persistence/store.ex)
can combine that change with the existing conditional checkpoint write.
Both writes must use the same transaction. The Store can reject unsupported
Plugins. A Store without this callback rejects all such changes.

An admission callback can provide a version for recovery. In that case,
the continuation stores the version and omits the live input. On recovery
the server repeats only those callbacks and checks their versions. This
keeps records and actor data out of storage while preserving the original
optimistic lock.

## Consequences

Waits, maintenance and failed Turns use the ordinary save path. Approve
a handoff before saving its successor. A rejection keeps the previous
state and prevents the successor from running. Publish the candidate
only after success. If the response is lost, check storage before a retry.
Transactions cannot cover external services.

See the [terminal commit tests](../../test/jido/agent_server/plugin_runtime/rules_test.exs).
