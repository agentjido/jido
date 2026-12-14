# 05_04 State Reduction

An Agent Plugin reads the complete state before and after an Action, then
reduces only its owned audit field.

## What you will learn

- How `prepare/2` reads the complete current Agent state without changing it.
- How a custom Directive owns its `validate/1` callback.
- How `reduce/2` reads the prior state, candidate state, prepared input, and
  validated Directives.
- How a reducer returns only its Plugin-owned state value.

## Read the code

The [test](state_middleware_test.exs) starts with count 0 and sends 2 with
label `first`. Find where the [Plugin](state_middleware.ex) records the before
and after counts. Compare the audit record on the candidate with the hosted
result.

## Run it

```sh
mix test.examples examples/05_plugins/05_04_state_reduction --warnings-as-errors
```

Expected result: the Action changes `count`. The Plugin records the count before and after the
Action, the validated note, and the number of successful Turns. Direct
evaluation returns a candidate. Live execution commits the same reduction.

## Important behavior

The Plugin uses `Jido.Plugin` and defines only its state callbacks. Core
controls state ownership and reduction order. The reducer reads the complete
candidate but can return only the Plugin-owned `audit` value.

## Limits

The audit field is committed state, not an append-only event log. The example
does not export or persist an audit history.

Previous: [Runtime Admission](../05_03_runtime_admission/README.md) | Next: [Directives and Hooks](../05_05_directives_and_hooks/README.md)
