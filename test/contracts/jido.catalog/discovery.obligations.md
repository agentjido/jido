---
modules:
  - Jido.Catalog.Discovery
---
# Catalog discovery obligations

## Purpose

Define offline bundled codec selection for `Jido.Catalog.Discovery` without
reading or mutating the published Catalog or authorizing targets.

### jido.catalog.discovery.I1 — Bundled codec selection is exact and offline
- **scope:** `Jido.Catalog.Discovery.bundled_codec/2`
- **must:** Select bundled Agent and Flow codecs only for an exact document type and version. Do not read or change the published Catalog and codec index. Do not authorize Catalog targets. Reject invalid, unknown, and unsupported selectors with structured Codec Issues. The caller supplies the trusted Catalog for decode.
- **kind:** security
- **status:** active
