# 11_16 Use Membership as a release barrier

A package needs both a build report and a test report. In round 1 the
build passes and the test fails. The coordinator has both reports.
The host records `:hold` before it opens round 2. Both checks pass in
round 2, so the host records `:publish`.

## Run it

From the repository root, install the locked dependencies once with
`mix deps.get`. Both commands then run offline.

```sh
MIX_ENV=test mix run examples/11_built_in_capabilities/11_16_barrier/demo.exs
mix test.examples examples/11_built_in_capabilities/11_16_barrier --warnings-as-errors
```

The runner waits for the missing test and rejects a duplicate build report.
After restore, look for the release key `{"package", 1}`. The host blocks
round 2 until it records the decision. A retry finds the same receipt.
Round 2 rejects a late report from round 1.

## Read the code

1. The [runner](demo.exs) calls [`ReleaseGate.open_next/2`](example.ex).
   The coordinator opens a round with `examples.11.16.step.open`.
   Membership expects one `examples.11.16.step.done` Signal from each
   job. The Action stores the results in `checks`. A failed test is a
   valid report.
2. The runner saves the complete Agent with `Jido.Persistence.snapshot/1`
   and restores it before recording a decision. `release_key/1` uses
   `Membership.complete?/2` to return the run ID and round together
   only when both reports have arrived.
3. The host calls `record/2` with its separate map of receipts. It records
   one decision per key and reuses the receipt on retry. Only two passing
   checks permit publication. The [tests](example_test.exs) show why
   the host checks the receipt before it sends the next open Signal.

## Limits

Membership checks reports. It cannot enforce host delivery. A direct
`Jido.Agent.cmd/2` call can open the next round after both reports arrive.
That replaces the prior round's results and release key. Use the host's
`open_next/2` to prevent this loss.

The runner has one writer and keeps each successful candidate Agent.
The [checkpoint](../../12_persistence/12_03_portable_checkpoint/README.md)
and the host receipts stay in memory. No package is published. A real host
must authenticate the reports, save the receipts and use the release key
to prevent repeated external effects.

[Previous example](../11_15_membership/README.md) | [Next example](../11_17_bus_receipts/README.md)
