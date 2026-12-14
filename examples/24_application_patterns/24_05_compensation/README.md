# 24_05 Compensation

An order reserves a resource and then confirms or releases it through an
explicit, idempotent settlement path.

## What you will learn

- How a Flow models compensation as normal business work.
- How one idempotency rule prevents a repeated reservation or release.

## Read the code

In the [test](compensation_test.exs), follow a declined charge through the
[Flow](compensation.ex). The test stops the Runner after reservation and
resumes saved work. The [test harness](../../../test/support/jido_exec/runner_harness.ex)
advances the steps. Inspect the ledger for a single reservation and release.
Compare that with the confirmed reservation in the approved case.

## Run it

`mix test.examples examples/24_application_patterns/24_05_compensation --warnings-as-errors`

Expected result: an accepted charge confirms its reservation. A rejected
charge releases its reservation once, including after managed execution
resumes.

## Important behavior

The ledger is the canonical state owner. Each operation has a stable
idempotency key. The recovery proof stops after reservation, restores progress,
and verifies that the reservation does not run twice.

## Limits

This example does not provide a distributed transaction or exactly-once
delivery. It does not define automatic compensation for an arbitrary Action
failure.

Reuse the settlement rules. The test controls the Runner directly. For
an application that uses public Jido recovery calls with an external
service, see [External uncertainty](../../13_durable_execution/13_07_external_uncertainty/README.md).

[Previous: Purpose Loop](../24_04_purpose_loop/README.md) |
[Next: Phoenix LiveView Chat](../24_06_phoenix_liveview_chat/README.md)
