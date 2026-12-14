# 00_01 Validated state

Define the portable state of one expense-approval Agent and reject invalid
state before work starts.

## What you will learn

- How an Agent declares state with `Jido.Joi`.
- How defaults and validation protect Agent creation.

## Read the code

Start with `instantiate!` in the [test](validated_state_test.exs).
The [state schema](validated_state.ex) fills in a draft when the caller
supplies only an ID. Follow the second test to see why `-1` fails at `[:state]`.

## Run it

```sh
mix test.examples examples/00_start_here/00_01_validated_state --warnings-as-errors
```

Expected result: valid state creates an Agent value and a negative amount is
rejected.

## Important behavior

The Agent is a value. This lesson does not start a process.

## Limits

The Agent has no routes or behavior yet.

Next: [Submit Action](../00_02_submit_action/README.md)
