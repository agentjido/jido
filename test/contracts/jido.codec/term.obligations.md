---
modules:
  - Jido.Codec.Term
---

# Storage term codec obligations

## Purpose

Protect strict BEAM-storage term validation and bounded diagnostic path
reporting in `Jido.Codec.Term`. The portable scan and the diagnostic walk
must agree on every nested value. Traversal order is observable only on failure.

## Obligations

### jido.codec.term.I1 — Strict BEAM-storage term validation

- **scope:** `Jido.Codec.Term.validate/2`, `Jido.Codec.Term.valid?/1`
- **must:** Accept storable Erlang terms and reject PIDs, ports, references, functions, improper lists, and non-byte-aligned bitstrings anywhere inside maps (keys and values), tuples, and lists. Return `:ok` when valid or `{:error, path}` for the first rejected term in deterministic traversal order, and return `{:error, []}` for an invalid or improper root path.
- **kind:** security
- **status:** active

### jido.codec.term.I2 — Bounded diagnostic paths

- **scope:** `Jido.Codec.Term.validate/2` error paths
- **must:** Cap reported diagnostic paths at 20 segments, truncate binary and atom segments to at most 64 bytes, keep integer map-key segments only within the exact bounded integer range, and replace out-of-range or compound map-key segments with indexed `{:map_value, index}` placeholders.
- **kind:** security
- **status:** active
