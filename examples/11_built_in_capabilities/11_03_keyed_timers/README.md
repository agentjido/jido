# 11_03 Keyed Timers

An Agent and Plugin combine replaceable OTP timers with an ordered batch policy.

## What you will learn

- How a Plugin runtime owns transient keyed timers.
- How Agent state uses timer generations to reject stale timeout Signals.

## Read the code

Send two items as shown in the [test](burst_buncher_test.exs). Follow the size
check in the [Agent](burst_buncher.ex) and the timer operations in the
[Plugin](timer.ex). Check `last_flush_reason` to see why the batch was sent.

## Run it

```sh
mix test.examples examples/11_built_in_capabilities/11_03_keyed_timers --warnings-as-errors
```

Expected result: a size or timeout flush emits one ordered batch, while stale
timer generations and duplicate item IDs do not drain the current buffer.

## Important behavior

Agent state owns the buffer and generation. The Plugin owns only live timers.
The buffer commits before the emitted batch is dispatched.

## Limits

The timers are not durable. Plugin or Agent loss removes pending timer processes.

Previous: [Scheduled Signals](../11_02_scheduled_signals/README.md) | Next: [Heartbeat](../11_04_heartbeat/README.md)
