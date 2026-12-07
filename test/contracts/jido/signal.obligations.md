---
modules:
  - Jido.Signal
  - Jido.Signal.Boundary
  - Jido.Signal.Codec
  - Jido.Signal.Context
---

# Signal value model obligations

## Purpose

Protect the canonical CloudEvents 1.0 Signal envelope, typed Signal
definitions, flat extension context attributes, wire encoding and decoding, and
bounded boundary sanitization.

## Obligations

### jido.signal.I1 — CloudEvents 1.0 envelope construction and typed definitions

- **scope:** `Jido.Signal.new/1`, `Jido.Signal.new/3`, `use Jido.Signal`
- **must:** Require explicit `source` and `type`, generate UUIDv7 IDs and `"1.0"` `specversion` without inventing `time` or `datacontenttype`, reject duplicate keyword attributes and invalid or fragment-bearing `dataschema` URIs on new Signals, and enforce static Joi data schemas and envelope defaults for typed `use Jido.Signal` definitions.
- **kind:** functional
- **status:** active

### jido.signal.I2 — Flat CloudEvents extension context validation

- **scope:** `Jido.Signal.Context`
- **must:** Store, read, and emit valid flat scalar CloudEvents extension attributes, accept unknown top-level attributes as context, and reject invalid extension names or compound values with structured validation errors.
- **kind:** functional
- **status:** active

### jido.signal.I3 — Canonical wire codec and legacy normalization

- **scope:** `Jido.Signal.Codec`
- **must:** Round-trip Signals and Signal lists through canonical CloudEvents maps, JSON, and `:erlang_term` formats without inventing missing required wire attributes. Preserve pre-existing `dataschema` fragments on wire input, normalize legacy `"1.0.2"` `specversion` to `"1.0"`, enforce payload byte bounds, and reject malformed wire inputs or repeated envelope keys cleanly.
- **kind:** persisted-format
- **status:** active

### jido.signal.I4 — Bounded boundary sanitization and public error containment

- **scope:** `Jido.Signal.Boundary` and Signal public boundary error surfaces
- **must:** Redact sensitive keys and secrets (including in compound map keys and structs), bound container depth, collection size, strings, and custom module names during sanitization and preview, handle malformed structs and invalid inputs without raising, and return structured Jido errors at public boundaries.
- **kind:** security
- **status:** active
