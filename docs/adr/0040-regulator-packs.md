# ADR 0040. Run control packs through existing Agent effects

- Status: Proposed
- Date: 2026-12-20
- Last reviewed: 2026-12-20

## Context

An application can check a condition once or maintain it across many
Agent Turns. A repair can change a resource outside the Agent. A failed
Turn must never start that repair.

## Decision

Use one Spark declaration for inline controls and reusable packs.
Lower it to static Plugin options and a Timer interval. Use ordinary
Actions and Flows through Exec. Require explicit enforcement, a host grant
and observed evidence before each conditional repair.

AgentServer commits the tick before dispatch. A supervised Plugin child
holds one completed batch and the server handle. A report Signal requests
collection. Admission matches the batch to the pending tick. The next
tick can collect the result if the report Signal was lost. Only the
Plugin reducer changes the committed reports.

## Consequences

One Agent has one static interval. A separate Timer declaration fails at
compilation. A lost batch suspends writes until a fresh compliant reading
with evidence. Applications own the accuracy of checks, conditional writes
and external idempotency. The Agent commit and external write are separate
transactions.

## References

- [Regulator guide](../../guides/built-in-plugins/regulator.md)
- [Plugin implementation](../../lib/jido/plugin/regulator.ex)
- [Regulator obligations](../../test/contracts/jido.plugin/regulator.obligations.md)
- [Recurring intervals](0008-stateful-recurring-intervals.md)
