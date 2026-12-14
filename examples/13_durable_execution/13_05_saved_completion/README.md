# 13_05 Saved Completion

A report and its completed Turn survive a lost storage reply.

## What you will learn

- AgentServer saves candidate state and the terminal receipt together.
- A completed Flow does not run again after restore.
- A caller Pending handle is local; it does not survive Server loss.

## Read the code

Read [the Agent and report Flow](saved_completion.ex). The Flow returns a report
and completion count. It has no recovery code. AgentServer owns recovery.

Follow the lost storage reply in the [test](saved_completion_test.exs). Compare
the report and completion count after reactivation to see whether the Flow ran
again.

The [completion probe](../support/durable_completion_probe.exs) counts
executions and controls the storage reply. It belongs to the test.

## Important behavior

The test adapter saves the final record, then holds the storage reply. The test
kills the Server at that boundary. The replacement loads the completed Agent
with a count of one. Execution hooks confirm that completed work did not repeat.
A later request starts a new Turn and increases the count to two.

Storage uses the File adapter.

## Limits

This proves process-loss recovery after a successful save. It does not provide
request deduplication, caller reply replay, or replay of post-commit effects.

## Run it

```sh
mix test.examples examples/13_durable_execution/13_05_saved_completion --warnings-as-errors
```

The restored count is 1. Only a new request raises it to 2.

Previous: [Accepted Work](../13_04_accepted_work/README.md) | Next: [Durable Wait](../13_06_durable_wait/README.md)
