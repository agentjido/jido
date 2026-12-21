---
modules:
  - Jido.AI.Budget.Run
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

### jido.ai.structured_calls.I2 — Shared limits and schema agreement

- **scope:** Jido.AI.Budget.Run, structured calls and Agent requests
- **must:** Reserve each call before inference across concurrent participants, retries and repairs. Respect tighter request limits and count completed usage. Stop before further calls if a required measurement is missing. Use the same closed schema for preflight, the provider and the final guard when a static definition or a request override supplies it.
- **kind:** functional
- **status:** active
