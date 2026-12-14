# 03_02 Steps and References

Three Steps use input, result, and context references in one Flow run.

## What you will learn

- How references move validated data between Steps.
- How compiled connections match the required data and ordering.

## Read the code

The [test](steps_and_references_test.exs) passes 3 as input and `total` as the
prefix in context. In the [Flow](steps_and_references.ex), follow `add_one`,
`double` and `label` in order. Compare the numeric value 8 with the final label
`total=8`.

## Run it

`mix test.examples examples/03_flow_execution/03_02_steps_and_references --warnings-as-errors`

Expected result: every Step runs with the referenced value and the Flow returns
the explicit final output.

## Important behavior

Each authored Step compiles to one Action node.

## Limits

This lesson does not introduce branches or parallel work.

[Previous: Single Action](../03_01_single_action/README.md) |
[Next: Choice](../03_03_choice/README.md)
