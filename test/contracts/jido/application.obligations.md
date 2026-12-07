---
modules:
  - Jido.Application
---

# OTP application composition obligations

## Purpose

Protect the single `:jido` OTP application composition root in
`Jido.Application`, its required supervision tree children, and default
telemetry handler attachment at startup.

## Obligations

### jido.application.I1 — Single OTP supervision tree and core child processes

- **scope:** `Jido.Application.start/2` and `Jido.Supervisor`
- **must:** Start `Jido.Supervisor` as the single `:one_for_one` OTP composition root for `:jido` with the required shared registries (`Jido.Signal.Registry`, `Jido.Blackboard.Registry`), `Jido.Exec.TaskSupervisor`, `Jido.Catalog.Discovery`, `Jido.Telemetry.AI.CorrelationStore`, `Jido.Instance.NamespaceRegistry`, `Jido.Persistence.ETS.Owner`, and the default `Runic.Runner`.
- **kind:** functional
- **status:** active

### jido.application.I2 — Default telemetry handler attachment at startup

- **scope:** `Jido.Application.start/2` telemetry initialization
- **must:** Attach the default core Jido and AI telemetry handlers as part of application startup so runtime observation is active once `Jido.Supervisor` is running.
- **kind:** functional
- **status:** active
