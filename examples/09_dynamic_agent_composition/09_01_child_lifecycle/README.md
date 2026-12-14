# 09_01 Logical Agent lifecycle

A Jido instance creates, activates, stops, and restores one durable logical
Agent without putting its process PID in domain state.

## What you will learn

- How stable identity survives activation replacement.
- How the Jido instance owns the activation process.

## Read the code

In the [test](child_lifecycle_test.exs), `Jido.create_agent/3` assigns
the Address with ID `worker` to [ChildLifecycle](child_lifecycle.ex).
Follow `increment_signal/1` to the `:increment` route. After the first
commit, the test stops the process and calls `Jido.activate_agent/2`
again. The PID changes. The count stays at 1.

## Run it

```sh
mix test.examples examples/09_dynamic_agent_composition/09_01_child_lifecycle --warnings-as-errors
```

Expected result: one stable Agent Address preserves committed state across two
different activation processes.

## Important behavior

The Agent record owns domain state. The Jido instance owns its current
AgentServer activation. Stopping the activation does not delete the record.

## Limits

This example has no dynamic parent Agent relation. It does not implement
adoption or ownership transfer.

[Previous: Signals and messaging](../../08_signals_and_messaging/README.md) |
[Next: Correlated Requests](../09_02_correlated_requests/README.md)
