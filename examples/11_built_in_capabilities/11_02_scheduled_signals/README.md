# 11_02 Scheduled Signals

An Agent uses Timer Directives to create later work after its current Turn commits.

## What you will learn

- How one-shot, recurring, and cancellation Directives change Timer state.
- Why the scheduled Signal runs as a separate Turn and commit.

## Read the code

Follow `schedule_once_signal/1` from the [test](scheduled_counter_test.exs)
into the [counter](scheduled_counter.ex). The first Turn schedules work and
leaves the count at 0. The next Turn changes it to 1 at revision 2.

## Run it

```sh
mix test.examples examples/11_built_in_capabilities/11_02_scheduled_signals --warnings-as-errors
```

Expected result: a one-shot schedule increments the counter in a second Turn,
and a recurring schedule can be added and cancelled.

## Important behavior

The request state commits before the Timer handles its Directive. Invalid
delays and schedule expressions do not change Agent or Plugin state.

## Limits

The Timer restores future recurring timers from saved Agent state. It does
not save, retry, or acknowledge the work that a timer emits. Use explicit
application state or a durable Signal Bus when that work must survive loss.

Previous: [Audit](../11_01_audit/README.md) |
Next: [Keyed Timers](../11_03_keyed_timers/README.md)
