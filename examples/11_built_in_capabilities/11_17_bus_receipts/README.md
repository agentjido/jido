# 11_17 Recover a lost Bus acknowledgement

Add 7 units of stock, then 3. The first Agent commits 7 units and disconnects
before it can acknowledge record 1. The restored Agent receives record 1
again, acknowledges it and adds only the next 3 units. The result is 10.

## Run it

From the repository root, install dependencies once with `mix deps.get`.
Then run the example and tests offline.

```sh
MIX_ENV=test mix run examples/11_built_in_capabilities/11_17_bus_receipts/demo.exs
mix test.examples examples/11_built_in_capabilities/11_17_bus_receipts --warnings-as-errors
```

```text
Checkpoint has 7 units and receipt 1
Delivered cursors: [1, 1, 2]
Acknowledged cursors: [1, 2]
2 Action starts, 10 units in stock
```

## Read the code

1. [The runner](demo.exs) creates two `examples.11.17.stock.add` Signals.
   [The local probe](support/recovery.ex) starts a Bus that stays alive
   when the Agent stops. It publishes both Signals in order.
2. [StockReceipts](example.ex) adds the units to the existing state.
   `Jido.Plugin.Bus.ReceiptClient` owns `:bus_receipt`. It saves the last
   delivery with the stock count at commit. The Action does no receipt work.
3. The probe uses synchronous commit telemetry to disconnect the first
   subscriber before acknowledgement. It saves and restores the Agent with
   `Jido.Persistence` and starts a new consumer on the same subscription.
4. [The tests](example_test.exs) count Action starts and check both receipts.
   They also publish the same Signal twice. A new record counts as a new
   addition, even with the same Signal ID. Two records of 7 give 14.

## Limits

Use one consumer, a trusted named Bus and immediate Turns. Protect the
latest checkpoint. It contains the full Signal. The receipt covers only
the last committed record. The application still owns duplicate business
requests and delivery of external effects. An effect can be lost after commit.

The probe waits up to five seconds per event, then fails. It removes the
telemetry handler and stops the Bus and Jido instance. The checkpoint and
Bus store stay in memory. A VM restart loses both.

[Previous example](../11_16_barrier/README.md)

[Next lesson](../11_18_character/README.md)
