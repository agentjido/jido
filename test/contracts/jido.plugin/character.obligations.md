---
modules:
  - Jido.Character
  - Jido.Character.Change
  - Jido.Character.Context.Renderer
  - Jido.Character.DSL
  - Jido.Character.Definition
  - Jido.Character.Ontology.Renderer
  - Jido.Character.Persistence.Adapter
  - Jido.Character.Persistence.Memory
  - Jido.Character.Persistence.Memory.TableOwner
  - Jido.Character.Plugin
  - Jido.Character.Renderer
  - Jido.Character.Schema
  - Jido.Character.Schema.Identity
  - Jido.Character.Schema.KnowledgeItem
  - Jido.Character.Schema.Memory
  - Jido.Character.Schema.MemoryEntry
  - Jido.Character.Schema.Personality
  - Jido.Character.Schema.Trait
  - Jido.Character.Schema.Voice
---

## Purpose

Keep character construction independent of the Agent runtime. Give each
opted-in Agent its own persona and prepare a limited profile for each Turn.

## Obligations

### jido.plugin.character.I1 — Portable configuration

- **scope:** `Jido.Character.DSL`, `Jido.Character.Plugin.normalize/1`, `init_state/1`
- **must:** Store one validated declaration for block, template and map input. Create identity and timestamps only at instantiation.
- **kind:** functional
- **status:** active

### jido.plugin.character.I2 — Versioned changes

- **scope:** `Jido.Character.Plugin.verify/2`, `reduce/2`, `dump/3`, `load/3`
- **must:** Keep the change routes exclusive to the authorized Action. Each accepted change consumes the expected version once, including evolution with no visible change. Use supplied days and never move the timestamp backwards. Reject process-local state. A failed or repeated change must preserve committed state, including after checkpoint recovery.
- **kind:** functional
- **status:** active

### jido.plugin.character.I3 — Standalone behavior

- **scope:** `Jido.Character`, renderers, schemas and persistence adapters
- **must:** Preserve caller-owned extension keys during nested updates. Preserve versioning, aging, memory decay, template defaults, renderer selection, exports and standalone storage without an Agent.
- **kind:** functional
- **status:** active

### jido.plugin.character.I4 — Approved profile

- **scope:** `Jido.Character.Plugin.prepare/2`
- **must:** Project only name, role, traits, values, voice settings and instructions. Omit private data and bypass custom renderers.
- **kind:** security
- **status:** active
