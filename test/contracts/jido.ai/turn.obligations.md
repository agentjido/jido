---
modules:
  - Jido.AI.Reasoning.Actions.DecideInput
  - Jido.AI.Reasoning.Actions.FinalizeTurn
  - Jido.AI.Reasoning.Actions.GuardInput
  - Jido.AI.Reasoning.Actions.GuardOutput
  - Jido.AI.Reasoning.Actions.ProjectConversation
  - Jido.AI.Reasoning.Actions.RecordModelAttempt
  - Jido.AI.Reasoning.Actions.StartRequest
  - Jido.AI.Reasoning.Result
---

## Purpose

Protect the shared request-turn contract used by all reasoning graphs. This
component owns request initialization, basic guards, model-attempt records,
terminal result values, the response envelope, and the versioned request
outcome observation. It captures the optional versioned inference reference
from trusted host context and preserves usage availability in each recorded
model attempt. It does not own strategy-specific routing.

## Obligations

### jido.ai.turn.I1 — One terminal request outcome

- **scope:** `Jido.AI.Reasoning.Actions.FinalizeTurn`
- **must:** Append exactly one `ai_request_outcome` entry for a terminal request and return the Session that contains it.
- **kind:** ordering
- **status:** active

### jido.ai.turn.I2 — Common response shape

- **scope:** `Jido.AI.Reasoning.Result`, final response data
- **must:** Return completed, blocked, and failed results with stable status, output, reason code, reason, reasoning, request identity, usage, budgets, and attempt summaries.
- **kind:** functional
- **status:** active

### jido.ai.turn.I3 — Model attempts are observations

- **scope:** `Jido.AI.Reasoning.Actions.RecordModelAttempt`
- **must:** Append one versioned model-attempt observation per provider attempt and keep that observation outside projected conversation messages.
- **kind:** persisted-format
- **status:** active

### jido.ai.turn.I4 — Unsuccessful requests do not enter later context

- **scope:** input and output guards, finalization, conversation projection
- **must:** Apply the configured text and byte limits before inference in every built-in reasoning Flow. Count graphemes across part boundaries. Keep the original string and part defaults unless the Agent overrides them. A request can only narrow these limits. Keep blocked and failed request data available for inspection while excluding their user, assistant, and tool messages from later model context.
- **kind:** security
- **status:** active

### jido.ai.turn.I5 — Stable versioned outcome fields

- **scope:** `ai_request_outcome` payloads
- **must:** Use version 1 portable fields for flow identity, status, output, reasons, timing, model and tool counts, retries, budgets, reasoning-step count, and usage across all core strategies.
- **kind:** persisted-format
- **status:** active

### jido.ai.turn.I6 — Output limits are configurable and observable

- **scope:** `Jido.AI.Reasoning.Actions.GuardOutput`, `limits.output_chars`
- **must:** Reject a final answer longer than `limits.output_chars`, name the limit in the rejection reason, and emit `[:jido, :ai, :limit, :exceeded]` without model output.
- **kind:** functional
- **status:** active

### jido.ai.turn.I7 — Admit Sessions before Turn creation

- **scope:** `Jido.AI.Reasoning.Actions.StartRequest`
- **must:** Require a valid open Session for either owner. Return a tagged error when a Session in the Turn cannot cross a storage boundary.
- **kind:** functional
- **status:** active

### jido.ai.turn.I8 — Character projection

- **scope:** `Jido.AI.Reasoning.Actions.StartRequest`, `Jido.AI.Reasoning.Actions.ProjectConversation`
- **must:** Use the committed Character profile once per request. Rebuild public history and the current task without storing the profile in the Session. Exclude ambiguous audience labels. Keep tool exchanges intact.
- **kind:** security
- **status:** active
