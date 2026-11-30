---
title: Jido schema policies
status: current
---

# Jido schema policies

Application definitions use Zoi directly. Jido uses the same schema values at
its input, stored-state, and export boundaries.

- Zoi parses external input. Typed commands can reject undeclared keys with
  `unrecognized_keys: :error`. Extensible event payloads can use `:preserve`.
- `Jido.Schema.initialize/2` adds checked defaults. `Jido.Schema.validate/2`
  checks an existing value without adding defaults or changing it. Agent state
  rejects undeclared fields at every level.
- Definition compilers check static authoring data and sort object and struct
  fields before they embed schemas. Ordered lists, keyword fields, effects,
  and union branches retain their order.
- Jido's tool and codec exports omit defaulted fields from the JSON Schema
  `required` list. The parser supplies those fields when callers omit them.

The shared policy is in [Jido.Schema](../../lib/jido/schema.ex).
[Schema tests](../../test/jido/schema_test.exs) cover the data lifecycle.
[Rebuild tests](../../test/jido/schema_rebuild_test.exs) check that equivalent
builds restore the same checkpoint and that a changed Action still fails
the code-reference check.
