# 10_03 Local Bus Broadcast

One declared local Bus broadcasts work outputs to three counted members.

## What you will learn

- How `Jido.Plugin.Bus.DSL` contributes an explicit local Bus.
- How connections carry root outputs through the Bus to members.
- Why a counted destination requires `delivery: :broadcast`.

## Read the code

Start with `Swarm.work_signal(%{value: 5})` in the [test](bus_swarm_test.exs).
Follow the two connections in [Swarm](swarm.ex) from the root to the Bus,
then to the workers. With `delivery: :broadcast`, each [Cell](../support/cell.ex)
gets the same value. The [runtime helper](../support/runtime.ex) waits
until all three totals are 5. The root records one send.

## Run it

```sh
mix test.examples examples/10_declared_agent_topologies/10_03_bus_broadcast --warnings-as-errors
```

Expected result: One root command commits and emits a work Signal. Each of the three members
commits its own Turn and records the value. Owner shutdown stops the owned
supervisor tree.

## Important behavior

The root commits its own Turn before the test waits for the workers.
An Action must call `emit/1` to produce an output. The connections forward
the output to every matching destination. Stopping the owner also stops
the Bus and workers.

## Limits

The test checks delivery to three local workers. It does not prove
durable delivery or an atomic update across the group.

[Previous: Direct Connections](../10_02_direct_connections/README.md) |
[Next: Nested Agents](../10_04_nested_agents/README.md)
