# 10_01 Named Agents

Two named members keep separate state under one owning Agent.

## What you will learn

- How `topology` declares members on a normal Agent definition.
- How `initial_state` gives each member its own starting values.
- How the owning AgentServer supervisor controls runtime lifetime.

## Read the code

Open the [test for separate state](independent_test.exs). The
[runtime helper](../support/runtime.ex) starts the [owner](independent.ex)
and its two members. Find their labels in `initial_state`.
The test builds a [Cell](cell.ex) work Signal with value 4 and sends it
to the left member. Its total becomes 4. The right snapshot stays the same.

The JSON test uses `Independent.registry/0` to encode and decode the
definition. It schedules work on the left member after startup to check
that the Timer Plugin also starts.

## Run it

```sh
mix test.examples examples/10_declared_agent_topologies/10_01_named_agents --warnings-as-errors
```

Expected result: The root and two members start. A command changes only the selected member.
Stopping the owner stops its member runtimes.

## Important behavior

Call `Jido.AgentServer.await_ready/2` before using the root. The tests use
`Jido.list_agents/2` and public snapshots to find example members by their
domain labels. They do not inspect private supervisor records.

These members have separate domain state and share the owning supervisor
lifetime. They are not independently supervised application roots.

## Limits

This example does not promise to preserve live member state when the whole
owner runtime restarts. A parent snapshot stores topology intent, not a
coordinated snapshot of running member states.

For children that a Turn creates at runtime, see
[dynamic children](../../09_dynamic_agent_composition/09_01_child_lifecycle/README.md).

[Previous: Topology overview](../README.md) |
[Next: Direct Connections](../10_02_direct_connections/README.md)
