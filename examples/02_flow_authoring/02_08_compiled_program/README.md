# 02_08 Compiled Program

Map and Choice remain named canonical components in the inspected Flow graph.

## What you will learn

- How higher-order components appear before execution.
- How their references produce a small dependency graph.

## Read the code

Locate `items` and `selected` in the [Flow](compiled_program.ex). The
[test](compiled_program_test.exs) inspects their dependencies before calling
`Jido.Exec.compile/2`. Compare the declared components with the resulting
workflow.

## Run it

`mix test.examples examples/02_flow_authoring/02_08_compiled_program --warnings-as-errors`

Expected result: `items` is a root, `selected` depends on it, and the graph has
no synthetic vertices.

## Important behavior

Authoring inspection preserves component identity before Runic compilation.

## Limits

This lesson does not prove Map concurrency or Choice branch execution.

[Previous: Inputs and Output](../02_07_inputs_and_output/README.md) |
[Next: Functional Builder](../02_09_functional_builder/README.md)
