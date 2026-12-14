# 17_05 Define a Custom Reasoning Flow

Use a normal Flow schema to define and override application reasoning input.

## What you will learn

- How a custom reasoning Flow owns defaults and validation.
- How Agent defaults and request input resolve through one Flow schema.

## Read the code

Compare the greeting defaults in the [Agent and
Flow](schema_driven_overrides.ex) with the route in the
[test](schema_driven_overrides_test.exs). Supply the greeting override for Ada.
The reply changes to “Good morning, Ada!” An unknown input key fails preflight.

## Run it

```sh
mix test.examples examples/17_ai_reasoning_flows/17_05_custom_reasoning_flow --warnings-as-errors
```

Expected result: Agent defaults apply, request values replace them, and unknown
input is rejected.

## Important behavior

The Flow produces a deterministic response. It does not call a model provider.

## Limits

The example does not compare model reasoning quality or select a strategy at
run time.

## Core Fit and Gaps

The public Flow schema and AI Agent reasoning declaration compose cleanly. No
private API or provider fixture is required. This example does not identify a
core SDK gap.

[Previous: Revision and adaptive reasoning](../17_04_revision_and_adaptive/README.md) |
[Next lesson](../17_06_reasoning_task_list/README.md)
