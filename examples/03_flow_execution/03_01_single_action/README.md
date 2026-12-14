# 03_01 Single Action

`Jido.Exec` lowers one Action to a canonical one-step Flow and returns its
validated result.

## What you will learn

- One Action and one authored Flow use the same execution model.
- The compiled workflow contains input, Action, and output nodes.

## Read the code

The [test](single_action_test.exs) compiles one [Action](single_action.ex).
Find the Action node among the workflow components, then follow the call with
value 3 and amount 2 to the result 5.

## Run it

`mix test.examples examples/03_flow_execution/03_01_single_action --warnings-as-errors`

Expected result: input values `3` and `2` return `%{value: 5}`.

## Important behavior

Action validation and instrumentation remain active because execution goes
through `Jido.Exec`.

## Limits

This lesson has no process, persistence, or effect dispatch.

[Next: Steps and References](../03_02_steps_and_references/README.md)
