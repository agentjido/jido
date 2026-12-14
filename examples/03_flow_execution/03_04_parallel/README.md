# 03_04 Parallel

Parallel Actions run with a concurrency bound and return results in declaration
order.

## What you will learn

- How to group three independent Actions.
- How ordered join results stay deterministic.

## Read the code

Find `Jido.Exec.run/2` in the [test](parallel_test.exs). It supplies 1, 2
and 3 to the [Flow](parallel.ex). The three branches of `checks` each call
`Double`. Compare their declaration order with the names in the result.

## Run it

`mix test.examples examples/03_flow_execution/03_04_parallel --warnings-as-errors`

The result contains `left`, `middle` and `right` in that order, with values
2, 4 and 6. This result alone cannot show whether the Actions overlapped.

## Important behavior

The complete Parallel block compiles to one execution node.

## Limits

This example uses the default concurrency limit. See the
[ordered batch test](../03_21_ordered_batch/concurrency_test.exs) for a
Map that sets a limit and holds workers to check it.

[Previous: Choice](../03_03_choice/README.md) |
[Next: Map](../03_05_map/README.md)
