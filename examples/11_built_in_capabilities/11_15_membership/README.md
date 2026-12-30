# 11_15 Collect worker bids with Membership

The compile job needs a price from `ash`, `birch` and `cedar`. The job
restores two bids and waits for `birch` to correct a negative price.
Two workers bid 5. The job selects `birch` by worker ID.

## Run it

From the repository root, install the locked dependencies once with
`mix deps.get`. Both commands then run offline.

```sh
MIX_ENV=test mix run examples/11_built_in_capabilities/11_15_membership/demo.exs
mix test.examples examples/11_built_in_capabilities/11_15_membership --warnings-as-errors
```

Look for the restored prices of 8 and 5. A second bid of 1 from `ash`
cannot replace the first bid. The job still reports `{:waiting, ["birch"]}`
after the negative bid. The corrected bid wins.

## Read the code

1. The [runner](demo.exs) calls [`BidRound.open/1`](example.ex) with
   `"compile"`. The Agent sets the expected worker IDs and sends
   `examples.11.15.job.open` through `Jido.Agent.cmd/2` to open round 1.
2. `bid/3` sends `examples.11.15.worker.bid`. Membership checks the job ID,
   round and sender. The Action checks the price and updates `bids`.
   A failed Action leaves the sender available for retry.
3. The runner calls `Jido.Persistence.snapshot/1` and `restore/1` after
   two replies. Both the prices and the received worker IDs survive.
   `result/1` checks `Membership.complete?/2` before it compares prices.
   The [tests](example_test.exs) change the arrival order and the prices
   to check the tie rule and the lower price rule.

## Limits

The runner keeps the candidate Agent from each successful command.
It keeps the previous Agent on error. The [checkpoint](../../12_persistence/12_03_portable_checkpoint/README.md)
stays in memory. The runner supplies the worker IDs and bids. A real host
must authenticate the senders. Selecting a winner starts no work.

[Previous example](../11_14_regulator/README.md) · [Next example](../11_16_barrier/README.md)
