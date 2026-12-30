# ADR 0044 Keep round membership in one Agent

- Status: Proposed
- Date and last review: 2026-12-30

## Context

An Agent can request a value from each peer or a bid from each worker.
Both exchanges require a fixed set of senders for one round. A repeated
receipt must not change the result, including after a checkpoint restore.

## Decision

Use an opt-in [Membership Plugin](../../lib/jido/plugin/membership.ex)
in the capabilities layer. It owns one [Agent state field](0019-one-owner-for-agent-state-fields.md).
A share selects the next set of senders. Preparation checks the swarm,
round and sender before the Action runs. Reduction updates the candidate
state. A failed Turn leaves the receipt available for retry.

## Consequences

The same checks apply to direct commands and AgentServer calls. No new
runtime process or dependency is needed. The application selects the
topology, authenticates the sender and handles delivery. Completion refers
only to this Agent's current round. A host that needs all Agents to finish
must collect their results separately.

See the [contract](../../test/contracts/jido.plugin/membership.obligations.md)
and [tests](../../test/jido/plugin/membership_test.exs).
