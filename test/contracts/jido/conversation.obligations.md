---
modules:
  - Jido.Session
---

## Purpose

Protect the portable, revisioned Session boundary in `value_model`. This
component owns Session revision rules, lifecycle immutability, portable
encoding and decoding, and Agent state validation. It uses the ordered history
from `jido.thread`.

## Obligations

### jido.conversation.I1 — Portable revisioned Session

- **scope:** `Jido.Session`
- **must:** Advance the Session revision consistently with changes to its
  Thread and preserve the nested history through Session encode and decode.
- **kind:** persisted-format
- **status:** active

### jido.conversation.I2 — Validate the portable Session boundary

- **scope:** `Jido.Session`
- **must:** Enforce portable Session invariants in Agent state. Read supported version 1 fields and defaults. Return a tagged error for conflicting fields and malformed nested data.
- **kind:** persisted-format
- **status:** active
