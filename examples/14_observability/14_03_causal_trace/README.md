# 14_03 Causal Trace

Match one committed Turn to the Signal that started it and to its telemetry.

## Read the code

1. In the [test](causal_trace_test.exs), [EventProbe](../support/event_probe.ex)
   attaches to the Agent ID before the call. Follow `compute_signal/1`
   with value 7 to the [Agent](causal_trace.ex).
2. The `compute` route doubles the input and saves 14 in both result fields.
   The call returns the Turn ID. The test reads the state from a snapshot.
3. Find the `:settled` event. Check its Turn ID against the call and its
   Signal ID against the request. The event also carries a trace ID.

## Run it

```sh
mix test.examples examples/14_observability/14_03_causal_trace --warnings-as-errors
```

## Limits

One Agent computes both values. This test does not check trace propagation
between Agents or parent and child spans. For a request between Agents,
see [Signal journey](../../08_signals_and_messaging/08_08_follow_one_signal/README.md).

[Previous: Metrics](../14_02_metrics/README.md) |
[Next: OpenTelemetry](../14_04_open_telemetry/README.md)
