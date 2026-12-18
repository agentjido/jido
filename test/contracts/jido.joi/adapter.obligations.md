---
modules:
  - Jido.Joi.Adapter
  - Jido.Joi.GuardedStruct
---

## Purpose

Protect external schema imports and their parity with native Joi schemas.

## Obligations

### jido.joi.adapter.I1 — Static schema adapters

- **scope:** `Jido.Joi.from/3`, `Jido.Joi.from!/3`, `Jido.Joi.Adapter`, `Jido.Joi.GuardedStruct`
- **must:** Accept only static schemas from explicit adapters. Preserve native Zoi parsing and JSON shape. Reject unsupported declarations and unsafe stored transforms. Keep optional packages out of the native path.
- **kind:** functional
- **status:** active
