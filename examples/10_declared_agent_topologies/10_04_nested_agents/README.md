# 10_04 Nested Agents

An Agent owns a team whose Agent definition declares two workers.

## What you will learn

- How an Agent definition can contain another Agent definition.
- How each nested Agent owns its declared member runtimes.
- How one failed worker restarts without replacing its sibling.
- Why a root snapshot contains topology intent but not current member state.
- How stopping the root stops its complete static subtree.

## Read the code

In [Hierarchy](hierarchy.ex), follow `:team` to `Hierarchy.Team` in
the same file. It declares two [Cell workers](../support/cell.ex).
The [first test](hierarchy_test.exs) starts the tree and uses
[`Runtime.labeled/3`](../support/runtime.ex) to find both workers.
It sends 3 to the first. Its total becomes 3 and the second snapshot
stays unchanged. The next test checks which process restarts after a crash.

## Run it

```sh
mix test.examples examples/10_declared_agent_topologies/10_04_nested_agents --warnings-as-errors
```

Expected result: The root, team, and two workers start. Workers keep separate
state. One failed worker restarts in isolation. Stopping the root stops the
complete team subtree.

## Important behavior

Containment comes from nested Agent declarations. There is no separate
`owns` graph or Controller. The definition stays fixed for the activation.

## Limits

A root snapshot saves the declaration. It does not save the current state
of every worker. This example stops the complete tree. To remove one team
while the root stays active, see `Jido.AgentServer.remove_topology_member/4`
in [Nested organization](../../23_collaborative_agent_systems/23_06_nested_organization/README.md).

[Previous: Local Bus Broadcast](../10_03_bus_broadcast/README.md) |
[Next: Built-in capabilities](../../11_built_in_capabilities/README.md)
