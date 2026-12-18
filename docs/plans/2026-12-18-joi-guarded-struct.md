---
title: Joi schema adapters and type parity
status: implementation
last-reviewed: 2026-12-18
---

# Joi schema adapters and type parity

Let Actions import an application schema while keeping Zoi as the native
schema format. The [Joi component](../components/joi.md) owns the interface.
Use `Jido.Joi.from/3` for results and `Jido.Joi.from!/3` for declarations.
Both accept an optional keyword list. There is no registry or library-specific
constructor. See the [authoring guide](../../guides/data/joi-validation.md).

## Delivery order

| Step | Depends on | Acceptance |
| --- | --- | --- |
| 1. Adapter contract | Native Joi | An external module can return an ordinary static Zoi schema. Reject malformed results and dynamic effects. |
| 2. Optional GuardedStruct | 1 | Compile on 1.18 without the library. On 1.20 project scalar and nested fields, validate once per parse and preserve defaults. Reject unsafe declarations and stored usage. |
| 3. Parity tests | 2 | Compare explicit outcomes, a hand-built Joi schema, the native builder and the imported schema. Test repeated input, error paths, strict and coercing modes, Action output and AI tool contracts. |
| 4. External Ash types | 1 | Use the existing V3 mapper in AshJido. Test the same scalar cases and compare native Ash casts with projected input types. Keep resource policy and Ash dependencies there. |

## Review rules

Use separate tests for missing keys, explicit null, false, zero, unknown
keys, duplicate keys and invalid nested data. A bare GuardedStruct type
annotation can accept a value of the wrong type. The imported shape must
enforce it. Generated values and arbitrary sanitizers cannot safely run
again in [tool resolution](../../lib/jido/ai/toolset.ex) and execution.

Compare JSON structure separately from runtime checks. Keep intentional
differences explicit when dependencies change. Preserve the strict
[checkpoint identity rule](../adr/0007-deterministic-schema-field-order.md).
Ship Jido before the dependent AshJido version. To withdraw an integration,
restore native schemas, rebuild affected Actions and remove the unused
optional package. No state migration is part of this change.
