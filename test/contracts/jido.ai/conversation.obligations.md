---
modules:
  - Jido.AI.ContentPartCodec
  - Jido.AI.Thread.Projection
---

## Purpose

Protect AI conversation projection into ReqLLM messages. This component owns
message encoding, content-part restoration, complete tool exchanges, and
bounded context selection. It uses the portable Session from
`jido.conversation` and the ordered history from `jido.thread`.

## Obligations

### jido.ai.conversation.I1 — Complete exchanges only

- **scope:** `Jido.AI.Thread.Projection.context/2`, `project/2`, `explain/2`
- **must:** Include an assistant tool request only when every call has one matching tool result. Assemble complete exchanges in chronological order with a linear list pass. Exclude incomplete exchanges without changing stored Thread entries.
- **kind:** functional
- **status:** active

### jido.ai.conversation.I2 — Observations stay outside model history

- **scope:** `Jido.AI.Thread.Projection.observe/5`, conversation projection
- **must:** Keep model attempts, tool attempts, review records, and request outcomes in the Thread while excluding them from ReqLLM message history.
- **kind:** security
- **status:** active

### jido.ai.conversation.I3 — Context limits keep recent complete turns

- **scope:** `Jido.AI.Thread.Projection.context/2`, `project/2`
- **must:** Apply message and byte limits to complete conversation turns. Keep the newest complete turn when older turns exceed a configured limit.
- **kind:** functional
- **status:** active

### jido.ai.conversation.I4 — Content parts survive projection

- **scope:** message encoding and ReqLLM restoration
- **must:** Preserve valid text, image, and file content parts, structured tool output metadata, tool call identity, and reasoning details through Thread storage and context restoration. Restore inline images and files with their original bytes and media metadata. Preserve file references when a saved part also has inline data.
- **kind:** persisted-format
- **status:** active

### jido.ai.conversation.I5 — Bounded caller-owned Session

- **scope:** `Jido.AI.Thread.Projection.window/2`
- **must:** Read only a newest-first prefix of indexed completed requests. Preserve complete exchanges, outcome markers, entry IDs and references in chronological order. Reject invalid batches and report an encoded Session overflow without silently dropping required context.
- **kind:** functional
- **status:** active
