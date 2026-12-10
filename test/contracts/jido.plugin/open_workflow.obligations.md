---
modules:
  - Jido.OpenWorkflow
  - Jido.OpenWorkflow.Compiler
  - Jido.OpenWorkflow.Expression
  - Jido.OpenWorkflow.Extension
  - Jido.OpenWorkflow.JQ
  - Jido.OpenWorkflow.Task
  - Jido.Plugin.OpenWorkflow
---

## Purpose

Compile the supported Open Workflow DSL 1.1.0 profile and run it through Jido
Flow or an Agent route.

## Obligations

### jido.plugin.open_workflow.I1 — Inert compilation

- **scope:** `Jido.OpenWorkflow`, `Jido.OpenWorkflow.Compiler`
- **must:** Compile supported YAML, JSON, and map documents to canonical Flow values. Reject malformed data, duplicate keys, dangling destinations, cycles, and unsupported task types with a validation error before running tasks.
- **kind:** functional
- **status:** active

### jido.plugin.open_workflow.I2 — Execution semantics

- **scope:** `Jido.OpenWorkflow.Task`, `Jido.OpenWorkflow.Expression`
- **must:** Preserve data filters, task scope, selected paths, and payload shapes. Return event Directives with a successful result. An uncaught workflow fault returns structured OWS error details and no effects. Catch clauses propagate host configuration errors.
- **kind:** functional
- **status:** active

### jido.plugin.open_workflow.I3 — Route composition

- **scope:** `Jido.OpenWorkflow.Extension`, `Jido.Plugin.OpenWorkflow`
- **must:** Contribute an exact Signal route to a compiled Flow module and use the normal Agent command and reply contract.
- **kind:** functional
- **status:** active
