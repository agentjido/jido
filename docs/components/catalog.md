---
title: Jido.Catalog component
status: current
last-reviewed: 2026-11-10
---

# Jido.Catalog component

Catalog is a passive registry of explicitly registered values for JSON hydration.
It guarantees registration; the consumer validates the value's domain role.

| Surface | Operations |
| --- | --- |
| Build | `new/1`, `new!/1`, `from_targets/3`, `from_targets!/3` |
| Inspect registrations | `get/3`, `get_by_target/2`, `list/1` |
| References | `resolve/2`, `reference/2` |
| Discovery | `ready?/0`, `catalog/0`, `list/0`, `get/2`, `get_by_target/1`, `refresh/1`, `bundled_codec/2`, `included_plugins/0` |

Entry owns ID, version, target, provider, and OTP application. Manifest supplies
ownership for a package contribution. IDs and versions have authoring defaults
and explicit overrides. `Catalog.new/1` and `Catalog.from_targets/3`
consistently return `{:error, %Jido.Catalog.Error{}}` (with `details.reason`).
Discovery collects normal DSL declarations and downstream manifests, then
publishes asynchronously. Failed refreshes keep the last valid Catalog;
duplicate IDs and versions reject a build with both sources.
`Discovery.included_plugins/0` returns the release's bundled first-party Plugin
modules (including `Jido.Plugin.BehaviorTree`, `Jido.Plugin.Blackboard.Server`,
`Jido.Plugin.Blackboard.Client`, and optional `Jido.Plugin.EctoState` when
loaded).

Normal hydration uses the current publication at each lookup, without pinning.
An explicit Catalog takes precedence for tests and exceptions. Before publication,
hydration reports `:catalog_not_ready`; an initial build failure reports
`:catalog_build_failed`. Callers own retries.

Catalog has no semantic kinds, filtered Views, revision API, domain target
validation, execution authority, module loading, waits, or retry policy.

Reach assigns Catalog values to `value_model` and Discovery to `composition`.
These are dependency layers, separate from the product component tree. Active
single-layer Covenant proof lives in
[`jido.catalog`](../../test/contracts/jido/catalog.obligations.md)
(`value_model`, owning `Jido.Catalog`, `Jido.Catalog.Entry`,
`Jido.Catalog.Error`, and `Jido.Catalog.Manifest`) and
[`jido.catalog.discovery`](../../test/contracts/jido.catalog/discovery.obligations.md)
(`composition`, offline bundled codec selection and application-wide discovery).

See [Catalog guide](../../guides/data/catalog.md) and
[ADR 0004](../adr/0004-passive-catalog-reference-resolution.md).

Hydration rejects registered module references when the module cannot load.
It does not defer missing-module failures to execution or compile source code.
Catalog itself continues to accept explicitly registered values without loading them.
