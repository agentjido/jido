# 13_14 Recover a durable topology handoff

Assign a ticket while the responder cannot accept work. Restart the team.
The responder records one assignment.

## Run it

```sh
mix test.examples examples/13_durable_execution/13_14_topology_handoff --warnings-as-errors
```

## Read the code

1. The [test](topology_handoff_test.exs) uses [restart_jido!/2](../../../test/support/jido_agent_server/case.ex)
   to select a file store. It pauses the responder with `Server.quiesce/1`.
2. Follow `assign_signal!/1` to the [team route](topology_handoff.ex).
   The `ticket.assign` route emits `ticket.assigned` to the first member
   named `:responder`. The team commits with one send pending. The
   responder still has zero assignments.
3. The test stops and activates the team. The saved send now reaches
   `Responder` in the same file. Its `record` step increments `assigned`.
   Check both results in the test. Pending sends fall to zero and
   assignments increase to one.

## Limits

This test restarts the team with its store intact. Acceptance of a Signal
does not guarantee delivery of a later external effect.

## Core Fit and Gaps

Jido keeps the pending handoff with the sender and tracks acceptance at
the receiver. See [durable topology](../../../guides/durability/durable-topology.md)
for retry rules and [external delivery](../../24_application_patterns/24_07_recoverable_external_delivery/README.md)
for a separate effect.

[Previous: Pending job recovery](../13_13_pending_job_recovery/README.md) |
[Next: Observability](../../14_observability/README.md)
