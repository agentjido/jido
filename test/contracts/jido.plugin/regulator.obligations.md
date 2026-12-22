---
modules:
  - Jido.Regulator
  - Jido.Regulator.DSL
  - Jido.Regulator.DSL.Entry
  - Jido.Regulator.DSL.Macros
  - Jido.Regulator.Evaluation
  - Jido.Plugin.Regulator
  - Jido.Plugin.Regulator.Command
  - Jido.Plugin.Regulator.Update
---

## Purpose

Keep reusable control packs and inline declarations on the same Action and
Flow execution path. Protect the authority to correct observed drift.

## Obligations

### jido.plugin.regulator.I1 — Authoring

- **scope:** `Jido.Regulator`, `Jido.Regulator.DSL`, `Jido.Plugin.Regulator`
- **must:** Lower one pack or inline block to the same static controls. Keep policy separate from params. Require unique controls, executable targets and one Timer for a live Agent.
- **kind:** functional
- **status:** active

### jido.plugin.regulator.I2 — Authority and evidence

- **scope:** `Jido.Regulator.run/2`, `Jido.Regulator.Evaluation`
- **must:** Default to observation. Require explicit enforcement, an exact host grant, a declared fix and a false verdict with valid evidence to attempt a write. Never dispatch effects from the targets.
- **kind:** security
- **status:** active

### jido.plugin.regulator.I3 — Verification

- **scope:** `Jido.Regulator.Evaluation`
- **must:** Attempt one fix at most per control per pass. Read again. Distinguish verified repair, continued drift, conflict and missing verification.
- **kind:** ordering
- **status:** active

### jido.plugin.regulator.I4 — Recurrence and bounds

- **scope:** `Jido.Plugin.Regulator`, `Jido.Regulator.Evaluation`
- **must:** Run checks and fixes after the tick commits. Record only the matching runtime result. Limit repeated attempts and pause after failed or uncertain writes until a compliant reading. Continue observing.
- **kind:** ordering
- **status:** active
