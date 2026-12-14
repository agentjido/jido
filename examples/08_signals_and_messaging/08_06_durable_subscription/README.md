# 08_06 Durable Subscription

A durable subscriber loses its process before acknowledgement and receives the
same stored record after it attaches again.

## What you will learn

- How a stable durable subscription ID owns one cursor.
- How acknowledgement advances delivery and process loss causes repetition.

## Read the code

Trace the cursor of the first delivery in the
[test](durable_subscription_test.exs). The [durable
client](durable_subscription.ex) loses its subscriber before acknowledgement.
Compare the repeated cursor with the first one before calling `acknowledge`.

## Run it

`mix test.examples examples/08_signals_and_messaging/08_06_durable_subscription --warnings-as-errors`

Expected result: the replacement subscriber receives the same cursor and then
acknowledges it.

## Important behavior

Delivery is ordered and at least once. The stable subscription ID, not the
subscriber PID, owns progress.

## Limits

The memory store does not survive Bus or BEAM loss. The Bus does not provide a
retry timer, dead-letter queue, lease, or competing-consumer policy.

## Core Fit and Gaps

Subscription identity, record cursor, process loss, repeated delivery, and
acknowledgement are public and directly testable. Cross-BEAM recovery needs an
application store that implements the Bus store contract.

[Previous: Bus Publish and Replay](../08_05_bus_publish_and_replay/README.md) |
[Next: Trace and Causation](../08_07_trace_and_causation/README.md)
