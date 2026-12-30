# Keep queue concurrency at or below eight

Read a local queue setting of 12. Start an Agent that lowers it to 8 and
checks the result. Change the setting to 16 and watch the Agent fix it again.

## Run it

From the project root, run the offline test.

```sh
mix test.examples examples/11_built_in_capabilities/11_14_regulator --warnings-as-errors
```

The test checks two verified repairs. Between them, the queue returns
`:unavailable`. The Agent reports `:unknown` and leaves that value unchanged.

## Read the code

The [test](queue_test.exs) first calls `Jido.Regulator.run/2` on the
[Controls pack](queue.ex). The check returns `:drift`. The test then starts
`Watcher` with the queue handle in its host context and grants the
`:concurrency` control permission to call `SetLimit`.

Every 100 ms, Timer sends `jido.regulator.tick`. After commit, the Plugin
runs `CheckLimit`. On drift, `SetLimit` compares the current value with the
observation before it writes. A fresh check verifies the correction.
The `jido.regulator.report` Signal requests a Turn to record the result.
The test reads the counts from the AgentServer snapshot.

## Limits

This example uses an Elixir Agent for the queue setting. It needs no
credentials. It tests local conditional writes only. A remote service must
provide its own concurrency control. The test stops both processes.

[Previous example](../11_13_open_workflow_batch/README.md) · [Next example](../11_15_membership/README.md)
