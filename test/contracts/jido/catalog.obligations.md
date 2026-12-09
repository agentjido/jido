---
modules:
  - Jido.Catalog
  - Jido.Catalog.Entry
  - Jido.Catalog.Error
  - Jido.Catalog.Manifest
---
# Catalog obligations

## Purpose

Define the `Jido.Catalog`, `Jido.Catalog.Entry`, `Jido.Catalog.Error`, and
`Jido.Catalog.Manifest` registration and resolution guarantees that document
owners use to map versioned external identifiers to trusted local values without
loading modules, running work, or creating atoms.

### jido.catalog.I1 — Registered identifiers are stable and inert
- **scope:** `Jido.Catalog.new/1, Jido.Catalog.from_targets/3, Jido.Catalog.resolve/2, Jido.Catalog.reference/2, Jido.Catalog.Entry.new/1, Jido.Catalog.Manifest.new/3`
- **must:** Resolve only explicitly registered ID/version pairs without loading modules, running work, deriving modules from stored IDs, or creating atoms. Reject malformed or unknown references and duplicate ID/version registrations with structured `Jido.Catalog.Error` values from `Jido.Catalog`. Apply authoring defaults before publication. Consumers own domain validation. Normal lookups use the current Catalog; explicit Catalogs take precedence.
- **kind:** security
- **status:** active
