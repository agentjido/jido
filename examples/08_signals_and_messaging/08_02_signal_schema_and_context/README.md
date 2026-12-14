# 08_02 Signal Schema and Context

One request keeps validated domain data separate from flat tenant transport
context.

## What you will learn

- How a custom Signal validates domain data.
- How `Jido.Signal.Context` validates CloudEvents extension attributes.

## Read the code

The [test](signal_schema_and_context_test.exs) builds `request-1` for
`tenant-7`. Follow [`new_for_tenant!/2`](signal_schema_and_context.ex). The
operation stays in the data. Read the tenant from context with the key
`tenantid`.

## Run it

`mix test.examples examples/08_signals_and_messaging/08_02_signal_schema_and_context --warnings-as-errors`

Expected result: valid data and `tenantid` remain separate; invalid data and
invalid context names fail.

## Important behavior

Context is flat transport metadata. Domain values stay in Signal data.

## Limits

A tenant context value is not proof of authorization.

[Previous: Signal Envelope](../08_01_signal_envelope/README.md) |
[Next: Router Precedence](../08_03_router_precedence/README.md)
