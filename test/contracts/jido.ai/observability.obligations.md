---
modules:
  - Jido.Telemetry.AI
  - Jido.Telemetry.AI.CorrelationStore
  - Jido.Telemetry.AI.OpenTelemetry
---

## Purpose

Protect the best-effort AI observation boundary. This component owns semantic
Agent, reasoning, and tool events, correlation data, metrics, safe logging,
and optional OpenTelemetry GenAI mapping. It does not own reporter setup,
sampling, export, or the work that it observes.

## Obligations

### jido.ai.observability.I1 — Correlated AI operation identifiers

- **scope:** Agent, ReqLLM model, reasoning, and tool event bridges
- **must:** Correlate request, run, turn, Session, Thread, model request, tool call, trace, and span identifiers without using raw prompt or result content.
- **kind:** functional
- **status:** active

### jido.ai.observability.I2 — Actual tool identity

- **scope:** tool semantic events and metrics
- **must:** Report the selected tool name, description, call ID, and implementation identity for both parallel and sequential calls. A recorded ReAct tool result reports the normalized outcome separately from the wrapper status and preserves the exact call ID for correlation. For a rejected call or result, include the guard stage and execution status. Omit the guard reason and tool payload.
- **kind:** functional
- **status:** active

### jido.ai.observability.I3 — Stable OpenTelemetry parentage

- **scope:** `Jido.Telemetry.AI.OpenTelemetry`
- **must:** Map Agent, model, reasoning, and tool operations to stable GenAI span names and attributes. Keep model and tool spans under the Agent span and keep work inside a tool under its tool span.
- **kind:** ordering
- **status:** active

### jido.ai.observability.I4 — OpenTelemetry remains optional

- **scope:** `Jido.Telemetry.AI.open_telemetry?/0`, `attach_open_telemetry/1`, and correlation child shutdown
- **must:** Work without the optional API or an active host tracer, never start an SDK, and contain bridge setup or callback failure without changing Agent work. With an active tracer, public attach requires a running correlation child. AI events are available without that child. End each in-flight span once on shutdown, including spans that race with cleanup. Never register an old span with a restarted child.
- **kind:** functional
- **status:** active

### jido.ai.observability.I5 — Bounded safe observation content

- **scope:** semantic event normalization and logging
- **must:** Emit fixed low-cardinality metrics and bounded descriptive metadata. Keep exact runtime identifiers for correlation. Exclude prompts, model output, reasoning text, tool arguments, tool results, Agent state, raw errors, and unsupported values.
- **kind:** security
- **status:** active
