# 01_04 Effects as Data

One Action prepares an email request and returns delivery intent as data.

## What you will learn

- How an Action returns ordered effect requests with normal output.
- Why `Jido.Exec` carries effects but does not dispatch them.

## Read the code

Find `message-1` in the [test](effects_as_data_test.exs). The
[Action](effects_as_data.ex) returns `:prepared` and a list with one effect.
Inspect the effect to see what a separate sender would need.

## Run it

`mix test.examples examples/01_actions/01_04_effects_as_data --warnings-as-errors`

Expected result: the caller receives one prepared result and one email effect
request. No email is sent.

## Important behavior

Effects are ordered data. A later host decides when and how to run them.

## Limits

This lesson does not provide delivery, retry, idempotency, or compensation.

[Previous: Errors and Output Validation](../01_03_errors_and_output_validation/README.md) |
[Next: Inline Actions](../01_05_inline_actions/README.md)
