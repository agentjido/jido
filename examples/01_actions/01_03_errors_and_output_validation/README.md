# 01_03 Errors and Output Validation

One Action makes a work failure and an invalid successful output visible as
different structured errors.

## What you will learn

- How an Action returns a `Jido.Error.ExecutionError`.
- How `Jido.Exec` rejects normal output that breaks the output schema.

## Read the code

Keep the weight at 2 kg as in the
[test](errors_and_output_validation_test.exs). Follow the
[Action](errors_and_output_validation.ex) with `:reject` and then
`:invalid_output`. The first call fails during execution. The second fails when
Jido validates the result.

## Run it

`mix test.examples examples/01_actions/01_03_errors_and_output_validation --warnings-as-errors`

Expected result: the three paths return an execution error, a validation
error, and one accepted result.

## Important behavior

An `{:ok, output}` tuple is not enough. The output must pass the declared
schema before it becomes an execution result.

## Limits

This lesson does not select a retry policy for either error.

[Previous: Action Context](../01_02_action_context/README.md) |
[Next: Effects as Data](../01_04_effects_as_data/README.md)
