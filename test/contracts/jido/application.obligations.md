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
- **must:** Start `Jido.Supervisor` as the single `:one_for_one` OTP composition root for `:jido` with `Jido.GlobalRegistry`, `Jido.Exec.TaskSupervisor`, and `Jido.Catalog.Discovery`. Keep only the Registry and Task Supervisor after discovery completes.
- **kind:** functional
- **status:** active

### jido.application.I2 — Default telemetry handler attachment at startup

- **scope:** `Jido.Application.start/2` telemetry initialization
- **must:** Attach the core Jido telemetry handler on successful application startup. Detach it when the application stops.
- **kind:** functional
- **status:** active

### jido.application.I3 — Host-owned standalone Runner

- **scope:** standalone `Jido.AgentServer` child spec
- **must:** Require an explicit compatible named Runner and allow a host to supervise that Runner and commit standalone Agent Turns.
- **kind:** functional
- **status:** active
