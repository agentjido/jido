---
modules:
  - Jido.AI
  - Jido.AI.StructuredOutput
  - Jido.AI.Actions.Embed
  - Jido.AI.Budget
  - Jido.AI.Budget.Run
  - Jido.AI.Context
  - Jido.AI.Context.Composition
  - Jido.AI.Context.Snapshot
  - Jido.AI.Recording
  - Jido.AI.ModelOptions
  - Jido.AI.Reasoning.Actions.CallModel
  - Jido.AI.Usage
---

## Purpose

Protect one provider-call lifecycle. This component owns model selection,
fallback and retry control, resource budgets, usage accounting, streaming
normalization, portable model failures, context snapshots, and embedding
requests. It does not own reasoning strategy routing.

## Obligations

### jido.ai.model_execution.I1 — Bounded retries and fallbacks

- **scope:** `Jido.AI.Reasoning.Actions.CallModel`
- **must:** Retry only retryable failures within the configured retry and model-call limits. Move through fallback models in order and return one normalized outcome for every attempt.
- **kind:** ordering
- **status:** active

### jido.ai.model_execution.I2 — Budgets stop new provider work

- **scope:** `Jido.AI.Budget`, model-call admission
- **must:** Check elapsed time, model calls, tokens, reported cost, tool rounds, and tool calls at their declared boundaries. Stop new work with a stable limit reason when a maximum is reached. An optional shared limit reserves each call before inference across concurrent participants, retries and repairs. Account for all completed usage and stop if a required measurement is missing.
- **kind:** functional
- **status:** active

### jido.ai.model_execution.I3 — Usage and cache accounting

- **scope:** `Jido.AI.Usage`, recorded model attempts
- **must:** Normalize and add provider usage, including tool-use input tokens, reasoning cost, and cache read, write, creation, and cached-token values. Preserve provider-reported totals.
- **kind:** functional
- **status:** active

### jido.ai.model_execution.I4 — Streaming and non-streaming parity

- **scope:** `Jido.AI.Reasoning.Actions.CallModel`
- **must:** Produce the same normalized final outcome and usage for streaming and non-streaming calls. Preserve whether the provider reported usage, including measured zero. A bound Turn requires a client that accepts its saved reference for each attempt. Never fall back to an unbound call. Publish ordered stream events without adding partial assistant messages to conversation history. Decode the Session once per model attempt and reuse the correlation data for each chunk.
- **kind:** ordering
- **status:** active

### jido.ai.model_execution.I5 — Portable model errors and contexts

- **scope:** `Jido.AI.Context`, `Jido.AI.Context.Snapshot`, model outcomes
- **must:** Start a composed task with a fresh system profile, an explicitly authorized projection and selected public text. Reject denied reads. Preserve the exact prepared ReqLLM request, store safe portable snapshots, summarize recorded attempt context without copying message content or a per-message inventory, and convert provider faults into bounded retryable or terminal data without raw exception or process-local values. Model options accept atom keys and known string names. Reject unknown string names and duplicate spellings.
- **kind:** security
- **status:** active

### jido.ai.model_execution.I6 — Embedding action contract

- **scope:** `Jido.AI.Actions.Embed`
- **must:** Accept one string or an ordered list of strings, use the selected embedding model, and return ordered vectors and usage or one normalized error.
- **kind:** functional
- **status:** active

### jido.ai.model_execution.I7 — Model attempt correlation

- **scope:** `Jido.AI.Reasoning.Actions.CallModel`, ReqLLM telemetry, model outcomes
- **must:** Assign each admitted model attempt a fresh portable identifier. Carry it through attempt and context preparation telemetry, ReqLLM options, and the normalized outcome. Resolve the ReqLLM request identifier by attempt, including for attempts that share a conversation.
- **kind:** functional
- **status:** active

### jido.ai.model_execution.I8 — Structured calls from Actions

- **scope:** `Jido.AI.generate_object/4`, `Jido.AI.StructuredOutput`
- **must:** Use the configured inference client or an explicit operation fixture. Check model output against the closed wire schema and the original Joi constraints. Preserve declared keys, defaults, valid answers, usage and provider errors. Reject malformed output without exposing response data. An opt-in recording matches each ID once against the prepared request and wire schema. Replay cannot start live inference. Report mismatches without disclosing prompts or replies.
- **kind:** functional
- **status:** active
