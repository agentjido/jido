---
modules:
  - Jido.Codec
  - Jido.Codec.Contract
  - Jido.Codec.Reference
  - Jido.Codec.Value
---
# Portable value and document codec obligations

## Purpose

Define the `value_model`-layer portable value, Catalog reference, and runtime
document routing guarantees owned by `Jido.Codec`, `Jido.Codec.Contract`,
`Jido.Codec.Reference`, and `Jido.Codec.Value`.

### jido.codec.I1 — Portable values have a closed round-trip grammar
- **scope:** `Jido.Codec.Value.encode/2, Jido.Codec.Value.decode/2`
- **must:** Round trip valid JSON scalars, proper lists, plain maps with supported keys, and registered atoms. Every successful decode must be encodable with the same Catalog. Reject invalid UTF-8, improper lists, structs, unsupported values or keys, duplicate decoded keys, invalid tags, and non-atom atom bindings. Complete-document limits are checked before portable value decoding.
- **kind:** persisted-format
- **status:** active

### jido.codec.I2 — Runtime document routing enforces envelope, publication, and containment guarantees
- **scope:** `Jido.Codec.encode/2, Jido.Codec.encode_json/2, Jido.Codec.decode/2, Jido.Codec.decode_json/2, Jido.Codec.Contract, Jido.Codec.Reference`
- **must:** Route versioned documents by string `type` and positive integer `vsn` across explicit codecs, `Jido.Codec.Encoder`, and the published Codec Index. Contain codec callback failures and invalid returns. Read the published Catalog only when needed; return `{:error, %Jido.Codec.Error.InternalError{}}` from encode and structured `Jido.Codec.Issue` errors from decode when a required publication is not ready or failed to build. Encode and decode exact `{id, vsn}` Catalog references without deciding target domain roles.
- **kind:** security
- **status:** active
