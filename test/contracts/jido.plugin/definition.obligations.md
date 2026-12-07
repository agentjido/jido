---
modules:
  - Jido.Plugin.Config
  - Jido.Plugin.Manifest
  - Jido.Plugin.Spec
  - Jido.Plugin.Spec.Agent
  - Jido.Plugin.Spec.Persistence
  - Jido.Plugin.Spec.Runtime
---

## Purpose

Protect the `definitions`-layer Plugin configuration, manifest, and spec
structures. `Jido.Plugin.Config` owns public deferred environment references.
`Jido.Plugin.Manifest` and `Jido.Plugin.Spec` (with its Agent, Runtime, and
Persistence facet structs) are internal definition structures validated and
consumed by `jido.plugin` and downstream consumers.

## Obligations

### jido.plugin.definition.I1 — Manifest and option validation

- **scope:** `Jido.Plugin.Manifest.owners/0`, `Jido.Plugin.Manifest.facet/2`, `Jido.Plugin.Manifest.validate/2`, `Jido.Plugin.Manifest.options_for/3`
- **must:** Keep owner order fixed as `:agent`, `:agent_server`, and `:persistence`. Require a valid module, positive version, at least one selected owner whose facet matches the Plugin module, and a valid owner-to-option-key map. Keep declaration option keys and each owner's mapped keys unique. Assign every declared option when a map is present, reject mappings to unselected or unknown owners, and require static option data. Give each owner only its assigned options and reject non-keyword option lists or unknown owners.
- **why:** Each consumer must receive a stable and isolated configuration view derived from valid manifest metadata.
- **kind:** functional
- **status:** active

### jido.plugin.definition.I2 — Aggregate and facet Spec structures

- **scope:** `Jido.Plugin.Spec`, `Jido.Plugin.Spec.Agent`, `Jido.Plugin.Spec.Runtime`, `Jido.Plugin.Spec.Persistence`
- **must:** Require `:module` and `:options` on `Jido.Plugin.Spec` and preserve the aggregate manifest and optional `:agent`, `:agent_server`, and `:persistence` facet fields. Keep `Jido.Plugin.Manifest` and `Jido.Plugin.Spec` (and its facet structs) internal rather than public authoring APIs.
- **why:** Normalized Plugin specs must enforce their required identity fields without exposing internal storage shapes as public API.
- **kind:** functional
- **status:** active

### jido.plugin.definition.I3 — Deferred environment references

- **scope:** `Jido.Plugin.Config.env/1`, `Jido.Plugin.Config.resolve/1`
- **must:** Create static `{:env, name}` deferred references without reading the environment, rejecting empty, non-UTF-8, `=`-containing, or null-byte variable names with `ArgumentError`. Resolve environment references recursively across plain maps, lists, keyword lists, and tuples while preserving map keys, keyword order, duplicate keyword entries, tuple shapes, structs, and ordinary values, keeping resolved values as exact strings. Return structured `Jido.Error.ValidationError` (`kind: :config`) with `:missing_env`, `:invalid_env`, or `:invalid_config` codes and exact paths without leaking sibling values or secrets.
- **why:** Plugin declarations must stay static and portable while resolving secrets lazily and safely at runtime without leaking configuration data in errors.
- **kind:** functional
- **status:** active
