---
modules:
  - Inspect.Jido.Signal.Router.State
  - Jido.Signal.Catalog
  - Jido.Signal.Router
  - Jido.Signal.Router.DSL
  - Jido.Signal.Router.Index
  - Jido.Signal.Router.Route
  - Jido.Signal.Router.State
---

# Signal routing and catalog obligations

## Purpose

Protect explicit Signal catalog registration and lookup, route specification
validation and pattern matching, compiled Router DSL modules, deterministic
route precedence, and safe Router state inspection.

## Obligations

### jido.signal.routing.I1 — Immutable Signal catalog registration, validation, and decode

- **scope:** `Jido.Signal.Catalog.new/1`, `validate/2`, `decode/3`
- **must:** Capture an immutable metadata snapshot of explicitly registered `use Jido.Signal` definitions keyed by exact `{type, dataschema}` pairs, reject duplicates, fragment-bearing `dataschema` URIs, invalid metadata, and faulty definitions at construction, and validate or decode Signals only against registered definitions.
- **kind:** functional
- **status:** active

### jido.signal.routing.I2 — Route validation, pattern grammar, and compiled DSL

- **scope:** `Jido.Signal.Router.Route`, `Jido.Signal.Router.DSL`, `Jido.Signal.Router.matches?/2`, `filter/2`
- **must:** Normalize and validate route tuples, `Route` structs, Signal module paths, and compiled `use Jido.Signal.Router` declarations. Match exact paths, single-segment `*`, and multi-segment `**` wildcards safely across deep paths without stack overflow while rejecting invalid patterns and newline characters at segment boundaries.
- **kind:** functional
- **status:** active

### jido.signal.routing.I3 — Deterministic route precedence and match filtering

- **scope:** `Jido.Signal.Router.route/2`, `Jido.Signal.Router.Index`, `Jido.Signal.Router.State`
- **must:** Return all matching route targets in deterministic precedence order: exact paths, then `*` wildcards, then `**` wildcards, then higher pattern complexity, then higher explicit priority, then earlier registration order. Apply optional match predicates to filter path matches.
- **kind:** ordering
- **status:** active

### jido.signal.routing.I4 — Router state management and safe inspection

- **scope:** `Jido.Signal.Router` route management and `Inspect` rendering of `Jido.Signal.Router.State`
- **must:** Support adding, removing, merging, and listing routes cleanly on immutable Router states, and render concise or verbose inspection summaries for all target shapes (including improper lists) without raising.
- **kind:** functional
- **status:** active
