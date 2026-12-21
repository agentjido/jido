---
modules:
  - Jido.AI.StructuredOutput
---

## Purpose

Protect the structured inference boundary for application Actions. The
existing model execution component owns the configured provider client.

## Obligations

### jido.ai.structured_calls.I1 — Typed replies from a configured model

- **scope:** Jido.AI.generate_object/4 and Jido.AI.StructuredOutput
- **must:** Use the configured inference client or an explicit operation fixture. Check model output against the closed wire schema and the original Joi constraints. Preserve declared keys, defaults, valid answers, usage and provider errors. Reject malformed output without exposing response data.
- **kind:** functional
- **status:** active
