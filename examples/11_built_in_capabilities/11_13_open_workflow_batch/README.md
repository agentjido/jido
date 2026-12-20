# 11_13 Fold a batch with Open Workflow

Import an Open Workflow batch document and return each reviewed record with
its original position.

## What you will learn

- Import a document as a canonical Flow value.
- Inspect the native Reduce component.
- Read a non-object result from a Jido output envelope.

## Read the code

The [test](example_test.exs) passes two records to [`Batch.run/1`](example.ex).
Follow `review` in the [YAML workflow](fixtures/batch.yaml). The Reduce step
adds each record ID and its position to the list. Compare positions 0
and 1 in the returned list with the order of `one` and `two` in the input.

## Run it

Install jq and run this command from the Jido root.

```sh
mix test.examples examples/11_built_in_capabilities/11_13_open_workflow_batch --warnings-as-errors
```

The result preserves record order and uses zero-based positions. An empty
list returns an empty list. A collection of more than 64 items faults before
the first iteration.

## Limits

The loop body has one `set` task. The example runs in memory through Exec.
For the supported import profile, see the
[Open Workflow guide](../../../guides/built-in-plugins/open-workflow.md).

## Core Fit and Gaps

Reduce already carries accumulator data and item indexes. The current Reduce
target is one Action. A loop body with multiple tasks and waits needs a
scoped Flow body and a recovery contract.

[Previous example](../11_12_open_workflow_route/README.md)

[Next example](../11_14_regulator/README.md)
