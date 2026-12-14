# 14_01 Agent Observation

An external collector distinguishes a committed Turn from a Turn that fails
before commit.

## What you will learn

- How to attach to semantic Jido telemetry events before Agent startup.
- How terminal event metadata reports status, stage, commit, and revision.

## Read the code

In the [demo](demo.exs), the [Agent](turn_observation.ex) records 7.
Its second route receives 11 and returns a delivery error. The [test](agent_observation_test.exs)
uses [EventProbe](../support/event_probe.ex) to compare the two settled
events. The revision stays at 1 after the error.

## Run it

```sh
mix test.examples examples/14_observability/14_01_semantic_telemetry --warnings-as-errors
```

Expected result: one Turn event reports a successful commit. The other reports
a validation failure with no commit and without exposing private Agent state.

The standalone collector also prints the public metric names:

```sh
MIX_ENV=test mix run examples/14_observability/14_01_semantic_telemetry/demo.exs
```

## Important behavior

The Agent emits no application telemetry and contains no observer callback.
The collector attaches and detaches outside the operation that it observes.

## Limits

The finite ETS probe is not a production exporter and has no queue or
backpressure contract.

This lesson stops at the Turn boundary. See
[Commit Before Effects](../../06_agent_server/06_05_commit_before_effects/README.md)
for a state commit followed by a separate effect failure.

`Jido.Telemetry.metrics/0` supplies current AgentServer counters and Turn
and persistence duration summaries. Lifecycle, commit, effects, and settlement
are point events with counters only. `turn.settled` records the commit result;
`effects.stop` can report a later failure without undoing it.

See [Runtime Inspection](../../06_agent_server/06_08_runtime_inspection/README.md)
for another way to observe a running Agent.

Previous: [Durable execution](../../13_durable_execution/README.md) |
Next: [Metrics](../14_02_metrics/README.md)
