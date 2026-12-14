# 03_06 Reduce

Reduce updates one accumulator in collection order.

## What you will learn

- How each item receives the current accumulator.
- Why Reduce runs its Action serially.

## Read the code

Follow `[1, 2, 3]` from the [test](reduce_test.exs) into the [Reduce
step](reduce.ex). The total becomes 6. Compare the empty input to see why the
initial value matters.

## Run it

`mix test.examples examples/03_flow_execution/03_06_reduce --warnings-as-errors`

The values `[1, 2, 3]` give a total of 6. An empty list gives 0. Addition
alone cannot detect a change in the order of the items.

## Important behavior

The complete Reduce compiles to one execution node.

## Limits

This lesson does not parallelize accumulator updates.

[Previous: Map](../03_05_map/README.md) |
[Next: Iterate](../03_07_iterate/README.md)
