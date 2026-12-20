# 02 Flow Authoring

These offline examples show how current Jido Flow authoring paths produce
canonical Flow data and a shallow dependency graph.

| Lesson | Task |
| --- | --- |
| [Single Step](02_01_single_step/README.md) | Build one data-authored Step. |
| [Dependency Graph](02_02_dependency_graph/README.md) | Derive data and control dependencies. |
| [DSL Flow](02_03_dsl_flow/README.md) | Build the same data with the Flow DSL. |
| [Stored JSON](02_04_stored_json/README.md) | Decode a trusted JSON document. |
| [Authoring Equivalence](02_05_authoring_equivalence/README.md) | Compare DSL, data, and JSON authoring. |
| [Validation](02_06_validation/README.md) | Reject invalid references and cycles. |
| [Inputs and Output](02_07_inputs_and_output/README.md) | Validate input and explicit output. |
| [Compiled Program](02_08_compiled_program/README.md) | Keep compound components shallow. |
| [Functional Builder](02_09_functional_builder/README.md) | Build one round of jury deliberation with pipes. |

Run the group with:

```sh
mix test.examples examples/02_flow_authoring
```
