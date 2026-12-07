---
modules:
  - Jido.Codec.Document
---
# Primitive codec document limit obligations

## Purpose

Define the owner-neutral complete-document resource bounds enforced by
`Jido.Codec.Document` before owner-specific decoding.

### jido.codec.compiler.I1 — Complete document limits stay owner-neutral
- **scope:** `Jido.Codec.Document.check/1, Jido.Codec.Reference, Jido.Codec.Value`
- **must:** Bound complete documents by nesting depth, collection size, total nodes, and proper-list shape before owner-specific decoding. Report the active maximum in structured limit error details. Do not treat this resource check as envelope, value, target, or semantic validation. Permit a downstream owner to compose the public APIs and share one Catalog with other document owners.
- **kind:** security
- **status:** active
