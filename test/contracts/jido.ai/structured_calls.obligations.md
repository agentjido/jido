---
modules:
  - Jido.AI.Context.Composition
  - Jido.AI.InferenceAttempt
  - Jido.Plugin.InferenceBudget
  - Jido.Plugin.InferenceRecording
  - Jido.AI.StructuredOutput
---

## Purpose

Protect the structured inference boundary for application Actions. The
existing model execution component owns the configured provider client.

## Obligations

### jido.ai.structured_calls.I1 — Typed replies from a configured model

- **scope:** Jido.AI.generate_object/4 and Jido.AI.StructuredOutput
- **must:** Reject duplicate option keys before dispatch. Use the configured inference client or an explicit operation fixture. Check model output against the closed wire schema and the original Joi constraints. Preserve declared keys, defaults, valid answers, usage and provider errors. Reject malformed output without exposing response data.
- **kind:** functional
- **status:** active

### jido.ai.structured_calls.I2 — Shared attempt limits

- **scope:** Jido.Plugin.InferenceBudget, structured calls and Agent requests
- **must:** Reserve each call before inference across concurrent participants, retries and repairs. Respect tighter request limits and count completed usage. Invalid counters cannot reduce prior charges. Stop before further calls if a required measurement is missing or inconsistent.
- **kind:** functional
- **status:** active

### jido.ai.structured_calls.I3 — Authorized task context

- **scope:** Jido.AI.Context.compose/2
- **must:** Start a fresh context with a system profile, an authorized projection, selected public text and one task. Reject conflicting profile sources and invalid task parts before recall. Reject denied reads, stale projections, profile replacement and invalid message types. Keep private metadata out of the prepared request, including metadata on recalled messages.
- **kind:** security
- **status:** active

### jido.ai.structured_calls.I4 — Match recorded requests before replay

- **scope:** Jido.Plugin.InferenceRecording and the prepared request
- **must:** Match each ID once against the prepared model, messages, options, saved text inference binding and wire schema. Detect duplicate, missing and unused entries. Replay needs no live client. Preserve provider retry decisions and token counts across JSON storage. A shared budget must count each replayed attempt, including an Agent repair. Report mismatches without disclosing prompts or replies.
- **kind:** functional
- **status:** active
