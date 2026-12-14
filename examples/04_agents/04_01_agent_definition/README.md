# 04_01 Agent Definition

A small Agent keeps a counter and changes it through one typed Signal route.

## What you will learn

- How to declare Agent state and an inline Action.
- How route defaults and generated command helpers work.
- How direct and live execution use the same Agent contract.

## Read the code

In the [test](minimal_agent_test.exs), each counter starts at 4. Check the
default amount in the [Agent](minimal_agent.ex). An empty Signal gives 5, an
amount of 3 gives 7 and an explicit 0 keeps 4. Compare direct and hosted
results.

## Run it

Run this command from the `jido` repository root:

```sh
mix test.examples examples/04_agents/04_01_agent_definition --warnings-as-errors
```

Expected result: the tests complete without failures. They show default and
explicit increments, unchanged state after invalid input, and separate state
for two Agent instances.

## Important behavior

Start an instance with `state:` and wait for readiness before using it:

```elixir
alias Jido.AgentServer, as: Server
alias Jido.Examples.MinimalAgent

{:ok, _instance} = Jido.start(name: MyJido)
{:ok, server} = Jido.start_agent(MyJido, MinimalAgent, id: "counter", state: %{count: 4})
:ok = Server.await_ready(server)
{:ok, signal} = MinimalAgent.increment_signal(%{amount: 3})
{:ok, %Server.TurnResult{status: :committed}} = Server.call(server, signal)
Server.snapshot(server).agent.state # %{count: 7}
```

An invalid amount does not change committed state. A later valid command can
still commit. Direct execution does not change the live Agent Server.

## Limits

This example does not teach Plugins, Directives, persistence, or concurrent
Turns.

Previous: [Flow Execution](../../03_flow_execution/README.md) | Next: [State Schemas](../04_02_state_schemas/README.md)
