# 24_07 Recoverable External Delivery

This application saves external delivery intent with Agent state, survives
process loss, retries an uncertain outcome with one stable effect ID, and
commits acknowledgement after the idempotent sink confirms the record.

## What you will learn

- How a Plugin owns delivery state, Directives, a supervised worker, and
  post-commit dispatch as one vertical capability.
- How an external system can apply a write and still return an uncertain
  outcome.
- How stable effect identity makes retry safe and acknowledgement explicit.
- Where explicit compensation belongs after reconciliation proves that a
  committed external change must be reversed.

## Read the code

1. In the [test](recoverable_external_delivery_test.exs), find
   `record_and_deliver_signal!`. The [Agent](../../support/recoverable_delivery/recoverable_delivery.ex)
   asks the [Plugin](../../support/recoverable_delivery/delivery_plugin.ex)
   to save effect `effect-1` with value 7.
2. The [worker](../../support/recoverable_delivery/delivery_worker.ex)
   reads pending work after commit. The [sink contract](../../support/recoverable_delivery/sink.ex)
   defines the call your adapter must implement.
3. The [memory sink](../../support/recoverable_delivery/memory_sink.ex)
   accepts the write but reports an uncertain outcome. The worker uses
   the same ID again. The test checks for a single record and a saved
   confirmation. See [compensation](../24_05_compensation/README.md) if a
   confirmed change must later be reversed.

The [demo](demo.exs) runs the delivery. The [outage
test](sink_unavailable_test.exs) restores the Agent before the sink accepts the
first delivery.

## Run it

`mix test.examples examples/24_application_patterns/24_07_recoverable_external_delivery --warnings-as-errors`

Expected result: delivery intent commits while the sink is unavailable. After
process replacement, the sink writes once but reports an uncertain result. A
retry with the same effect ID succeeds, and the Agent commits acknowledgement.

`mix run examples/24_application_patterns/24_07_recoverable_external_delivery/demo.exs`

## Important behavior

The Agent record is the canonical owner of pending delivery intent. The sink is
the canonical owner of the external record. The state commit occurs before
delivery. Delivery can repeat. Confirmation is a later Agent Turn. Compensation
must use its own stable operation ID and only start after outcome reconciliation;
the separate compensation lesson proves that branch.

For a retry inside an interrupted Flow step, see
[External Uncertainty](../../13_durable_execution/13_07_external_uncertainty/README.md).

## Limits

The memory sink is not durable and cannot reproduce a real network partition.
The delivery and compensation examples are separate protocols, not one atomic
transaction. Completed effect IDs need a retention policy.

## Core Fit and Gaps

Plugin vertical ownership, commit-before-effects, supervised runtime children,
persistence, and stable Agent Addresses compose into recoverable delivery.
Ordinary Directives alone do not promise replay. The Plugin makes pending work
durable and the external adapter makes repeated delivery idempotent.

- Logical owner: delivery Agent Address.
- Process owner: current AgentServer and Plugin worker activation.
- Canonical state owner: Agent Plugin state for intent; sink for external
  record.
- Commit point: pending intent commit, followed later by confirmation commit.
- Persisted data: pending and completed effect IDs and values.
- Retry boundary: one sink delivery by stable effect ID.
- Idempotency rule: the same effect ID and value is success; a different value
  is a conflict.
- Injected failure: unavailable sink, process loss, then uncertain outcome.
- Recovery result: one external record and one completed acknowledgement.
- Limits and non-guarantees: no distributed transaction spans Agent and sink.

[Previous: Phoenix LiveView chat](../24_06_phoenix_liveview_chat/README.md)

[Next: Controlled Agent Upgrade](../24_08_controlled_agent_upgrade/README.md)
