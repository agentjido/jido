# ADR 0025 — Scope startup services by lifetime

- Status: Accepted
- Date: 2026-12-06

## Context

A host can run several Jido Instances on one node. The application also
supports standalone execution and Signal Buses. Shared Registry failure can
affect services that belong to separate Instances.

## Decision

Start a unique, node-local `Jido.GlobalRegistry`, a direct execution Task
Supervisor, and a temporary Catalog discovery task. Use keys tagged by
resource type in the shared Registry. Keep standalone execution support
through the public Bus and Exec APIs.

Keep Agent and Blackboard names in the Instance Registry. An Instance
supervisor holds its namespace lock until it exits and stores its namespace
in its own runtime table. Board ownership uses an Instance-scoped lock that
lives with the board process, including through Registry replacement.

Named Instances start their own Runner. A standalone AgentServer uses a Runner
that the host supplies. The host can supervise `Jido.Telemetry.AI` and
`Jido.Persistence.ETS` when it uses those capabilities.

## Consequences

After Catalog discovery exits, two permanent children remain under
`Jido.Supervisor`. A Registry restart cannot release a namespace claimed by
a live Instance. The shared Registry also holds a bounded set of Agent startup
errors so callers can retrieve a reason after a failed activation exits.

See the [implementation plan](../plans/2026-12-06-jido-startup-refactor.md).
