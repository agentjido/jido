# 04_03 Route Selection

One Agent selects an exact order route, an order wildcard, or a final fallback.

## What you will learn

- How the first matching route in declaration order selects the handler.
- Why specific routes must come before broader routes and the fallback.
- How direct and live execution select the same route from the same Signal.

## Read the code

The [test](route_selection_test.exs) uses the [router](route_selection.ex) to
build each Signal. Compare `state.handler` after direct execution with the same
field on the hosted Agent. Try the exact match, wildcard and fallback in order.

## Run it

```sh
mix test.examples examples/04_agents/04_03_route_selection --warnings-as-errors
```

Expected result: `order.create` uses the first, exact route. Another order
command uses the next, single-wildcard route. Unrelated input uses the final
fallback. Direct and live execution produce the same state for each Signal.
A separate test moves the wildcard first and proves that it then wins for
`order.create`.

## Important behavior

Jido selects the first matching route in declaration order. Exact routes have
no automatic preference over wildcard routes. Route paths must be unique.
Selection happens before Jido prepares or runs the route Action. A handler
failure does not cause Jido to try the next route.

Use a `**` route only when the Agent has a defined fallback policy, and put it
last. Without a matching route, the command returns
`%Jido.Error.ValidationError{code: :unmatched_input}`.

## Limits

This example does not build a second application dispatcher. It uses the Agent
route table as the command boundary.

Forward and transform routes are shown in
[Direct Connections](../../10_declared_agent_topologies/10_02_direct_connections/README.md).
They produce explicit Directives rather than changing domain state. Routes
select the first match; output connections select all matching edges.

Previous: [State Schemas](../04_02_state_schemas/README.md) | Next: [Pure Execution](../04_04_pure_execution/README.md)
