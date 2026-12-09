---
title: Jido.Trace component
status: current
last-reviewed: 2026-11-10
---

# Jido.Trace component

`Jido.Trace` owns one validated W3C trace value and its propagation through the
Jido runtime.

## Public contract

The component has two proof surfaces.

### Trace value

| Surface | Public operations |
| --- | --- |
| Creation | `new/0,1`, `child/1,2`, `with_causation/2` |
| W3C carrier | `from_traceparent/1,2`, `to_traceparent/1` |
| Validation | `schema/0`, `valid?/1` |
| Projection | `telemetry_context/1`, `metadata/1` |

The value contains trace and span IDs, trace flags, optional tracestate,
optional parent span, and optional application causation ID (when non-nil, a
non-empty valid UTF-8 string without control characters).

### Trace context

`Jido.Trace.Context` starts a Turn context, stores process-local context,
captures it for task transfer, restores it around work, propagates it to a
Signal, and clears local context. `propagate_to/2` rejects empty, invalid
UTF-8, or control-character causation IDs (`{:error, :invalid_args}`) and
invalid active trace contexts (`{:error, :invalid_trace_context}`). Its exports
are runtime-facing. Most are marked `@doc false`.

## Architectural boundary

### Owns

- Valid W3C version-00 traceparent and tracestate values.
- Root and child span identity.
- Application causation metadata.
- Process-local capture and restoration.
- Transfer to outbound Signals.
- The bridge between Jido trace context and optional OpenTelemetry context.

### Does not own

- Signal storage of trace data. `Jido.Signal.Context` owns that attachment.
- Telemetry event schemas, metrics, logs, sampling, export, or SDK startup.
- AgentServer Turn behavior or Plugin scheduling behavior.

### Dependency position

The component spans two Reach layers, with a separate single-layer Covenant
owner for each proof surface (see [ADR 0013](../adr/0013-telemetry-proof-ownership.md)):

- `Jido.Trace` is in `primitives` (Covenant owner `jido.trace`).
- `Jido.Trace.Context` and `Jido.Trace.Context.Captured` are in `execution`
  because context propagation coordinates with Signal carriers and
  `Jido.Telemetry.OpenTelemetry` (Covenant owner `jido.trace.context`).

## Covenant and evidence

Trace has two active, single-layer Covenant components:

- `jido.trace` (`primitives`, obligation `jido.trace.I1`): W3C Trace values
  and their use by `Jido.Signal.Context`.
- `jido.trace.context` (`execution`, obligation `jido.trace.context.I1`):
  process-local Turn context, task capture/restoration, outbound Signal
  propagation, and cleanup.

Tests exist in `test/jido/trace_test.exs`, telemetry trace tests, AgentServer
effect tests, scheduler tests, and Signal property tests.

## Boundary review

Trace is one product component with value (`jido.trace`) and context
(`jido.trace.context`) proof surfaces, separate from `jido.telemetry`. Each
Covenant profile owns modules from one Reach layer, matching `.reach.exs` and
[ADR 0013](../adr/0013-telemetry-proof-ownership.md).

## Sources

- [`Jido.Trace`](../../lib/jido/trace.ex)
- [`Jido.Trace.Context`](../../lib/jido/trace/context.ex)
- [Trace Covenant obligations](../../test/contracts/jido/trace.obligations.md)
- [Trace context Covenant obligations](../../test/contracts/jido.trace/context.obligations.md)
- [ADR 0013: Telemetry and Trace proof ownership](../adr/0013-telemetry-proof-ownership.md)
- [Reach layers](../../.reach.exs)

