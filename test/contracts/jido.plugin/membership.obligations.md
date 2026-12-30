---
modules:
  - Jido.Plugin.Membership
---

## Purpose

Protect the local round and sender checks in the Membership Plugin.

## Obligations

### jido.plugin.membership.I1 — Declaration and initial state

- **scope:** `Jido.Plugin.Membership.state_spec/1`
- **must:** Require distinct nonblank Signal types, a nonblank swarm ID and a fixed or scheduled set of nonblank sender IDs.
- **kind:** functional
- **status:** active

### jido.plugin.membership.I2 — Round order and sender identity

- **scope:** `Jido.Plugin.Membership.prepare/2`, `Jido.Plugin.Membership.complete?/2`
- **must:** Allow one share per round and one receipt per expected sender. Start the next round only after completion. Reject foreign, stale or skipped rounds and exhausted schedules. Pass unrelated Signals through.
- **kind:** ordering
- **status:** active

### jido.plugin.membership.I3 — Commit and restore

- **scope:** `Jido.Plugin.Membership.reduce/2`
- **must:** Count successful Turns only. Restore the active sender set, prior receipts, totals and remaining schedule so that a replay cannot count twice.
- **kind:** functional
- **status:** active
