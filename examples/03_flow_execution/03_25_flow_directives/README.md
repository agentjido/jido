# 03_25 Flow Directives

A multi-step Flow returns one ordered Directive batch only after every
component succeeds.

## What you will learn

- How Directives from several Flow components keep canonical execution order.
- How a successful side component can contribute a Directive without becoming
  the final Flow output.
- How failure discards the complete batch before commit and dispatch.

## Read the code

Follow `run_signal/1` from the [test](flow_directives_test.exs) to the [Agent
and Flows](flow_directives.ex). The candidate count is 3. Compare the returned
labels with the order in which the [Plugin](effects.ex) records the effects.

## Run it

```sh
mix test.examples examples/03_flow_execution/03_25_flow_directives --warnings-as-errors
```

Expected result: direct execution returns `first`, `side`, and `final` in order.
Live dispatch sees the committed version. The failing Flow changes no state and
dispatches no record.

## Important behavior

Flow collects Directives from each successful component. It returns the batch
only after the complete execution succeeds. AgentServer validates the candidate
and batch, commits once, and then dispatches in batch order.

The host application supervises the Registry that addresses the Plugin
runtime. The example does not use Jido's private instance registry.

## Limits

This example teaches the Agent integration boundary. Detailed Flow scheduling,
dependency, and executor mechanics belong to `jido_action` tests.

For recovery across restarts, see [Durable execution](../../13_durable_execution/README.md).

[Previous: Executable Continuation](../03_24_executable_continuation/README.md) |
[Next: Agents](../../04_agents/README.md)
