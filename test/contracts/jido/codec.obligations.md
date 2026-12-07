---
modules:
  - Jido.Codec.Reference
  - Jido.Codec.Value
---
# Portable value codec obligations

## Purpose

Define the `Jido.Codec.Value` and `Jido.Codec.Reference` portable value encoding
and decoding guarantees shared across document owners.

### jido.codec.I1 — Portable values have a closed round-trip grammar
- **scope:** `Jido.Codec.Value.encode/2, Jido.Codec.Value.decode/2`
- **must:** Round trip valid JSON scalars, proper lists, plain maps with supported keys, and registered atoms. Every successful decode must be encodable with the same Catalog. Reject invalid UTF-8, improper lists, structs, unsupported values or keys, duplicate decoded keys, invalid tags, and non-atom atom bindings. Complete-document limits are checked before portable value decoding.
- **kind:** persisted-format
- **status:** active
