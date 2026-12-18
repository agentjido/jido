---
modules:
  - Jido.Persistence.AgentBackend
  - Jido.Persistence.Binary
  - Jido.Persistence.Ecto.Agent
  - Jido.Persistence.Ecto.Agents
  - Jido.Persistence.Ecto.AgentRow
  - Jido.Persistence.Ecto.AgentState
---

## Purpose

Protect the physical representation of the single Agent record owned by
`Jido.Persistence`. The existing persistence contract defines identity,
record validity, revisions, namespace checks and logical deletion.

## Obligations

### jido.persistence.agent_backend.I1 — Lossless Agent state

- **scope:** `Jido.Persistence.Ecto.AgentRow`, `Jido.Persistence.Ecto.AgentState`
- **must:** Restore ordinary state from the SQL state column. Retain types and values that JSON cannot represent. Reject malformed recovery data or disagreement between the row and checkpoint. Redact state in default inspection.
- **why:** A second copy of Agent state could disagree with the last confirmed write.
- **kind:** persisted-format
- **status:** active

### jido.persistence.agent_backend.I2 — One storage authority

- **scope:** `Jido.Persistence.AgentBackend`
- **must:** Use the SQL row for Ecto and the binary Store for other adapters. Isolate Agent rows by store. Reject a legacy byte record at an otherwise empty SQL Address. Use the authority's backend for Mesh writes and preserve explicit upgrade options. Reject a stale conditional write. Distinguish a rejected write from an uncertain outcome. Do not write a second Agent record to the byte table.
- **why:** All callers must see the same committed record for an Address.
- **kind:** ordering
- **status:** active
