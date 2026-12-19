---
modules:
  - Jido.Durable.Discovery
  - Jido.Durable.Inspection
---

## Purpose

Expose confirmed work to direct Flow hosts. The existing
[operation contract](../jido/durable.obligations.md) retains ownership of
execution admission, recovery reads and deadlines.

## Obligations

### jido.durable.debugging.I1 — Committed execution inspection

- **scope:** `Jido.Durable.inspect_execution/2`
- **must:** Read a committed revision, confirmed root component paths and open
  waits without mutation. Keep accepted inputs separate from saved decisions.
  Omit payloads and match values. On a definition mismatch, limit inspection
  to saved identity, revision and compatibility. Keep resume blocked.
- **why:** A new observer must be able to explain recovery without a trace.
- **kind:** functional
- **status:** active

### jido.durable.debugging.I2 — Namespace-scoped execution discovery

- **scope:** `Jido.Durable.list_executions/2`
- **must:** Bound each page to direct executions in the instance namespace.
  Keep ready work and pending deadlines visible independently. Exclude
  resolved waits from open work. Report unsupported storage explicitly.
- **why:** A host must find stored work after it loses its process state.
- **kind:** functional
- **status:** active

### jido.durable.debugging.I3 — Optional component budget

- **scope:** `max_components` on direct start, resume and signal operations
- **must:** Stop after the requested number of root components. Confirm the
  checkpoint before reporting progress. Do not admit the next component on a
  failed save. Exclude internal routing and retain the default unlimited mode.
- **why:** A debugger must step through the original Flow without extra waits.
- **kind:** ordering
- **status:** active
