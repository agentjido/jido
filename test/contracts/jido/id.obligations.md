---
modules:
  - Jido.Id
---

# Identity obligations

## Purpose

Protect RFC 9562 UUIDv7 and deterministic UUIDv8 creation, validation,
timestamp extraction, and byte-order comparison in `Jido.Id`.

## Obligations

### jido.id.I1 — RFC 9562 UUIDv7 generation, validation, and ordering

- **scope:** `Jido.Id.uuid7/0`, `Jido.Id.uuid7?/1`, `Jido.Id.uuid7_timestamp/1`, `Jido.Id.compare_uuid7/2`
- **must:** Generate unique RFC 9562 UUIDv7 strings carrying version 7, variant 2, and a Unix millisecond timestamp. Accept valid mixed-case UUIDv7 strings and reject malformed shapes, wrong versions, wrong variants, and non-binaries. Extract embedded timestamps and compare complete 16-byte values case-insensitively, raising `ArgumentError` for invalid UUIDv7 inputs.
- **kind:** functional
- **status:** active

### jido.id.I2 — Deterministic UUIDv8 formatting

- **scope:** `Jido.Id.uuid8/1`
- **must:** Format the first 16 bytes of caller-owned binary data deterministically into a canonical lowercase UUIDv8 string with version 8 and variant 2 bits set. Reject binaries shorter than 16 bytes with `ArgumentError`.
- **kind:** functional
- **status:** active
