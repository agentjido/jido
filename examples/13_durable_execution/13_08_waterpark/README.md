# 13_08 Waterpark

This example proves the durable Agent activation model in one Jido Instance.
It creates 20 long-lived Agents. Normal delivery uses `Jido.Agent.Address`, not a
process identifier. Active Agents stay warm for a short time. Idle Agents
passivate and restore from the same durable state.

See [Distributed Waterpark](../../26_distributed_agents/26_09_distributed_waterpark/README.md)
to move guests between BEAM nodes and check each guest's saved visits.

## What you will learn

The ExUnit test also proves these cases:

- A worker restart keeps the activation ID.
- Passivation and reactivation change the activation ID.
- A matching Signal resumes a durable Flow Turn.
- The Instance wake capability delivers a due timer to a passivated Agent.
- The resident activation count returns to zero after the idle timeout.

## Read the code

Follow the first guest in the [test](waterpark_test.exs) through passivation
and reactivation in the [Waterpark](waterpark.ex). The saved count reaches
three visits. For the approval case, compare the Turn ID before the wait and
after the Agent wakes.

## Run it

Run the bounded proof:

```sh
mix test.examples examples/13_durable_execution/13_08_waterpark --warnings-as-errors
```

## Important behavior

The example does not start another Instance or BEAM node. It has no mesh,
placement, or remote routing code. A later mesh can route the same Agent Address to
the owning Instance without a change to AgentServer.

`Jido.Examples.Durable.Waterpark.load/3` is an optional local load helper. Its
default count is 1,000 Agents. It is not part of the normal test run.

## Limits

The bounded test is not a capacity claim. It does not start another BEAM node,
measure sustained load, or prove remote placement and routing.

Previous: [External Uncertainty](../13_07_external_uncertainty/README.md)

[Next: Durable Flow Start and Result](../13_09_durable_flow_start/README.md)
