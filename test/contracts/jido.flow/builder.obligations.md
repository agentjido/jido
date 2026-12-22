---
modules: [Jido.Flow.Builder]
---
# Flow builder obligations

## Purpose

Build ordinary Flow data with functions. See the
[public Flow API](../../../guides/reference/public-api-reference.md#flows-and-expressions)
and the [data definition guide](../../../guides/flow-data/authoring-runtime-data.md).

### jido.flow.builder.I1 — Pipeline defaults preserve Flow behavior

- **scope:** `Jido.Flow.Builder`
- **must:** Turn a pipeline into the same validated Flow as the equivalent
  data definition. Preserve explicit parameters, collection references,
  dependencies and output. Pass updated items to the next Map over the
  same key. Accept built Flow values as Reduce and Iterate bodies. Preserve
  nested steps through inspection and serialization. Keep the Map item
  when binding shared data. Reject conflicting shared and explicit
  parameters and unknown builder options. Return graph
  validation errors from `build/2` and raise them from `build!/2`.
- **kind:** functional
- **status:** active
