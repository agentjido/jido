---
modules:
  - Jido.Joi
  - Jido.Joi.Adapter
  - Jido.Joi.GuardedStruct
  - Jido.Joi.ParseError
  - Jido.Joi.Runtime
  - Jido.Joi.Runtime.PolicyNode
  - Jido.Joi.Schema
---

# Joi schema facade obligations

## Purpose

Protect the curated `Jido.Joi` data-schema facade, its parse/initialize/validate
lifecycle, stored-schema safety checks, static schema purity checks, and JSON
Schema required-field projection.

## Obligations

### jido.joi.I1 — Curated schema facade and data lifecycle

- **scope:** `Jido.Joi` exports, `parse/3`, `parse!/3`, `initialize/2`, `validate/2`, `Jido.Joi.ParseError`
- **must:** Expose only the supported Jido schema subset without unsupported Zoi helpers. Parse external input with open map validation by default, initialize stored state by filling missing defaults while preserving explicit nullable values, validate stored values without adding defaults, and raise `Jido.Joi.ParseError` on `parse!/3` failure.
- **kind:** functional
- **status:** active

### jido.joi.I2 — Stored-schema safety and unchanged-value validation

- **scope:** `Jido.Joi.validate_stored_schema/1`, `initialize/2`, `validate/2`, `Jido.Joi.Runtime`
- **must:** Reject stored schemas that strip unrecognized keys, apply value-changing transforms, or carry malformed effects lists with `:joi_invalid_stored_schema`. Detect refinements that mutate values during stored validation and report `:joi_changed_value` with structured path and message accessors.
- **kind:** security
- **status:** active

### jido.joi.I3 — Static schema purity and path diagnostics

- **scope:** `Jido.Joi.validate_static/1`, `Jido.Joi.Schema`
- **must:** Reject process-local runtime values, improper lists, anonymous schema effects, and malformed effect lists during static validation with exact diagnostic paths, while accepting named MFA schema effects.
- **kind:** security
- **status:** active

### jido.joi.I4 — JSON Schema required-field projection

- **scope:** `Jido.Joi.to_json_schema/1`
- **must:** Omit fields filled from a top-level default from `required`, preserve required fields whose defaults sit only inside a nullable branch, apply the rule recursively across nested objects, arrays, and nullables, and treat a field named `:default` as ordinary data.
- **kind:** functional
- **status:** active

### jido.joi.I5 — Static schema adapters

- **scope:** `Jido.Joi.from/3`, `Jido.Joi.from!/3`, `Jido.Joi.Adapter`, `Jido.Joi.GuardedStruct`
- **must:** Accept only static schemas from explicit adapters. Preserve native Zoi parsing and JSON shape. Reject unsupported declarations and unsafe stored transforms. Keep optional packages out of the native path.
- **kind:** functional
- **status:** active
