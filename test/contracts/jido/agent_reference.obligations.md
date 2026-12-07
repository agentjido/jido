---
modules:
  - Jido.Agent.Address
---

## Purpose

Protect the stable logical Agent Address value (`Jido.Agent.Address`). An
Address identifies one logical Agent by exact `{namespace, partition, id}`
without runtime location, process, Agent module, definition revision,
activation, or storage metadata. Live namespace binding, Registry resolution,
and operation routing stay with `jido.instance`.

## Obligations

### jido.agent_reference.I1 — Address identity construction and validation

- **scope:** `Jido.Agent.Address.schema/0`, `new/1`, `new!/1`, `validate/1`, `new_scoped/3`, `validate_namespace/2`, `operation_options/3`
- **must:** Construct and validate an exact `{namespace, partition, id}` Address with nonempty binary `namespace` and `id`, optional nonempty binary `partition` defaulting to `nil`, and no runtime, process, code, activation, or storage fields. Preserve exact case and whitespace in identity values. Reject missing, empty, non-binary, unknown, or serialized keys and invalid inputs with a structured `Jido.Error.ValidationError`. Enforce strict scoped option validation, namespace matching, and operation identity conflict checks before runtime work begins. Make `new!/1` raise the exact validation error returned by `new/1`.
- **why:** Stable logical identity must be self-contained and validated independently of any live runtime process or instance.
- **kind:** functional
- **status:** active

### jido.agent_reference.I2 — Versioned public map encoding and decoding

- **scope:** `Jido.Agent.Address.to_map/1`, `to_map!/1`, `from_map/1`, `from_map!/1`
- **must:** Encode a valid Address into the exact version-1 string-keyed map containing `"version"`, `"namespace"`, `"partition"`, and `"id"`, and decode that map back to the identical Address struct. Reject non-Address values, mutated invalid structs, unsupported versions, missing or extra keys, atom or mixed keys, and empty string fields with a structured `Jido.Error.ValidationError`. Make `to_map!/1` and `from_map!/1` raise the exact validation error returned by their non-bang counterparts.
- **why:** Portable Address exchange across process and storage boundaries requires one strict, lossless, versioned representation.
- **kind:** persisted-format
- **status:** active
