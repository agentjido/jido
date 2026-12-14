# 05_02 Prepared Input

An Agent Plugin reads the source Signal and returns one portable input under
its package key.

## What you will learn

- How `prepare/2` receives a read-only preparation value.
- How direct and live execution use the same pure preparation.
- How an Action reads `context.plugin_inputs[Package].prepared`.
- How preparation rejects input without changing the Signal.

## Read the code

Inspect the original Signal in the [test](prepared_input_test.exs). Follow the
[Plugin and Agent](prepared_input.ex) to see where the tenant `acme` comes
from. Compare the Signal ID and subject after direct and hosted execution.

## Run it

```sh
mix test.examples examples/05_plugins/05_02_prepared_input --warnings-as-errors
```

Expected result: direct and live commands select the same tenant. They preserve
the Signal ID and subject. A missing tenant subject fails before route
execution.

## Important behavior

Preparation returns portable data under the Plugin package key. It cannot
change the source Signal or Agent state. Direct and live execution both use
this pure boundary.

## Limits

Prepared input is not live authorization. This example does not use private
runtime state or grant external authority.

Previous: [Plugin-Owned State](../05_01_plugin_owned_state/README.md) |
Next: [Runtime Admission](../05_03_runtime_admission/README.md)
