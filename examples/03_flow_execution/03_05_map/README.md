# 03_05 Map

Map applies one Action to an ordered collection with bounded concurrency.

## What you will learn

- How one Action receives every item.
- How item failures can be collected as data.

## Read the code

The [test](map_test.exs) passes `[2, -1, 4]` to the [Flow](map.ex).
The `items` step gives `DoublePositive` each value and its index.
`on_error: :collect_errors` keeps the failure at index 1. The test
checks that index 2 still contains 8.

## Run it

`mix test.examples examples/03_flow_execution/03_05_map --warnings-as-errors`

Expect a result of 4, an error for the negative value, and a result of 8.

## Important behavior

The Map compiles to one execution node. This call uses the default limit.
See [Ordered Batch](../03_21_ordered_batch/README.md) to set
`max_concurrency` and check how many items run at once.

## Limits

This lesson does not stream unbounded input or persist per-item progress.

[Previous: Parallel](../03_04_parallel/README.md) |
[Next: Reduce](../03_06_reduce/README.md)
