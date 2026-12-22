---
modules:
  - Jido.AI.InferenceAttempt
  - Jido.Plugin.InferenceBudget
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

### jido.ai.structured_calls.I2 — Shared attempt limits

- **scope:** Jido.Plugin.InferenceBudget, structured calls and Agent requests
- **must:** Reserve each call before inference across concurrent participants, retries and repairs. Respect tighter request limits and count completed usage. Stop before further calls if a required measurement is missing.
- **kind:** functional
- **status:** active
