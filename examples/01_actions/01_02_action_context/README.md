# 01_02 Action Context

One quote Action reads runtime tax policy from context without adding it to
portable request input.

## What you will learn

- How Action input carries requested work.
- How execution context carries runtime services and policy.

## Read the code

The [test](action_context_test.exs) supplies 10,000 cents as input and 725
basis points in context. Find both arguments in the
[Action](action_context.ex). The total is 10,725 cents. Omit the context to see
which value the caller must supply.

## Run it

`mix test.examples examples/01_actions/01_02_action_context --warnings-as-errors`

Expected result: a 7.25 percent policy produces a total of `10_725` cents.

## Important behavior

Missing runtime policy returns a structured error. The Action does not use a
global configuration value.

## Limits

Context is caller-owned and is not portable or persisted by this lesson.

[Previous: Input and Output Schemas](../01_01_input_output_schemas/README.md) |
[Next: Errors and Output Validation](../01_03_errors_and_output_validation/README.md)
