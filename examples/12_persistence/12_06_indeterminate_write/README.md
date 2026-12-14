# 12_06 Indeterminate Write

An uncertain persistence result blocks work on stale live state and suppresses
an unconfirmed Directive.

## What you will learn

- How Jido treats a lost write reply as an indeterminate result.
- Why the old activation becomes faulted until the application reconciles or
  stops it.

## Read the code

In the [test](indeterminate_write_test.exs), follow the
[Agent](indeterminate_write_probe.ex) through a write to the [fault
adapter](indeterminate_store.ex). A lost reply leaves the first activation
uncertain. Inspect the replacement snapshot to see that the count reached 1.

## Run it

`mix test.examples examples/12_persistence/12_06_indeterminate_write --warnings-as-errors`

Expected result: storage contains the candidate revision, no output Signal is
sent, and the activation remains registered but blocks another command until
the application reconciles it. Reconciliation replaces the process from the
authoritative record, after which normal stop succeeds.

## Important behavior

Stored bytes do not prove that the live command committed. Recovery must read
the authoritative record before work continues. A direct stop is rejected as
`unsafe_resume`. The test reconciles through the stable Agent Address, then stops
the replacement and proves process cleanup.

## Limits

The example does not prescribe automatic restart, a shutdown reason, or cross-node ownership.

## Core Fit and Gaps

The public store behavior, uncertain `TurnResult`, operational status, and
stable Address recovery operations expose the boundary without private runtime
access. An application must reconcile before it can stop this activation
safely. Jido does not guess whether an indeterminate remote write won. The
[hibernate and activation guide](../../../guides/agent-servers/hibernate-thaw-and-activate.md#handle-a-failed-hibernation)
now gives reconcile-before-stop as the standard operator response.

Previous: [Durable Delete](../12_05_durable_delete/README.md) | Next: [Definition Revision](../12_08_definition_revision/README.md)
