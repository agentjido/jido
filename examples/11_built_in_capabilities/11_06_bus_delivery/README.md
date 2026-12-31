# 11_06 Bus Delivery

An Agent consumes ordered Signals from a replayable local Bus subscription.
The subscription supports acknowledgement and retry; the example store is in memory.

## What you will learn

- How the Bus Client Plugin routes matching records into Agent Turns.
- How the Bus Manager starts before the Client becomes ready.
- How commit acknowledgement, retry order, and stable Signal IDs work together.

## Read the code

Start at the two records in the [first test](bus_delivery_test.exs). Compare
the test fixture with the [Bus delivery Agent](bus_delivery.ex). While delivery
is blocked the revision stays at 0. Follow the commit of the first record
before checking the second.

## Run it

```sh
mix test.examples examples/11_built_in_capabilities/11_06_bus_delivery --warnings-as-errors
```

Expected result: matching records commit in order, a failed Turn retries before
later input, and a restarted Client continues its subscription.

## Important behavior

Declare `Jido.Plugin.Bus.Manager` before `Jido.Plugin.Bus.Client` when one Agent
owns and consumes the Bus. `AgentServer.await_ready/2` returns only after the
Client has subscribed to the Manager-owned Bus.

The Bus acknowledges a record only after the Turn commits. The Agent accepts
an already committed Signal ID so that a repeated delivery can be
acknowledged. The Client rebuilds its durable subscription after replacement.
Both Plugin runtimes stop with the Agent owner.

## Limits

The example Bus and cursor use local memory. This does not prove disk durability.

To protect a single committed record across a restart, see
[Recover a lost Bus acknowledgement](../11_17_bus_receipts/README.md).

Previous: [Sensor Manager](../11_05_sensor_manager/README.md) | Next: [Standalone approval chart](../11_07_statechart_approval/README.md)
