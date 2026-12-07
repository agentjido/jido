---
modules:
  - Jido.Codec.Compiler
  - Jido.Codec.Document
  - Jido.Codec.Encoder
  - Jido.Codec.Encoder.Any
  - Jido.Codec.Error
  - Jido.Codec.Index
  - Jido.Codec.Issue
---
# Primitive codec compiler and document obligations

## Purpose

Define the `primitives`-layer codec guarantees owned by `Jido.Codec.Compiler`,
`Jido.Codec.Document`, `Jido.Codec.Encoder`, `Jido.Codec.Error`,
`Jido.Codec.Index`, and `Jido.Codec.Issue`.

### jido.codec.compiler.I1 — Complete document limits stay owner-neutral
- **scope:** `Jido.Codec.Document.check/1, Jido.Codec.Document.check_json/2, Jido.Codec.Document.decode_json/2`
- **must:** Bound complete documents by nesting depth, collection size, total nodes, JSON byte length, duplicate keys, and proper-list shape before owner-specific decoding. Report the active maximum in structured limit error details. Do not treat this resource check as envelope, value, target, or semantic validation. Permit a downstream owner to compose the public APIs and share one Catalog with other document owners.
- **kind:** security
- **status:** active

### jido.codec.compiler.I2 — Compile-time Joi codecs enforce schema and bounded decoding rules
- **scope:** `use Jido.Codec, Jido.Codec.Compiler`
- **must:** Compile `from_map/1`, `from_map!/1`, `decode/1`, `decode!/1`, `dump/1`, and `json_schema/0` from one static Joi schema. Apply wire aliases, encode/decode callbacks, and nil omission consistently across decoding, dumping, and generated JSON Schema. Reject duplicate JSON keys, improper lists, and over-limit documents before schema decoding, and refuse to dump colliding wire keys.
- **kind:** security
- **status:** active

### jido.codec.compiler.I3 — Primitive codec index, error, and issue types stay bounded and deterministic
- **scope:** `Jido.Codec.Encoder, Jido.Codec.Encoder.Any, Jido.Codec.Error, Jido.Codec.Index, Jido.Codec.Issue`
- **must:** Index document codecs by unique `{type, vsn}` pairs and unique current encoder targets. Normalize codec decode diagnostics into valid JSON-compatible `Jido.Codec.Issue` values with bounded paths and details, and classify runtime codec failures as Splode `Jido.Codec.Error` invalid or internal errors.
- **kind:** security
- **status:** active
