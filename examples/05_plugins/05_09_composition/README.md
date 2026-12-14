# 05_09 Composition

One Agent combines a pure tenant input with a live authorization input.

## What you will learn

- How each Plugin owns separate `prepared` and `runtime` input slots.
- How pure preparation and live admission compose before route execution.
- How an Action explicitly selects the package inputs that it needs.
- How one rejection prevents all executable work.

## Read the code

Start with the Signal in the [test](composition_test.exs). It has subject
`tenant/ACME` and a test token. The two [input Plugins](inputs.ex)
prepare the tenant name and check the token separately.
The [Agent](composition.ex) combines them. The committed owner is
`acme:operator` and the accepted count is 1.

## Run it

```sh
mix test.examples examples/05_plugins/05_09_composition --warnings-as-errors
```

Expected result: a valid tenant and live token commit one owner value. A
rejection from either Plugin prevents route execution and state change.

## Important behavior

The example does not use a shared mutable context. Each Plugin has one isolated
input record with a pure slot and a live slot. The Action names each package
whose data it consumes.

## Limits

This example composes two inputs only. It does not define a general policy
language or allow one Plugin to change another Plugin's input.

Previous: [Plugin DSL](../05_07_plugin_dsl/README.md) | Next: [Identity](../05_10_identity/README.md)
