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
in its own runtime table. Startup with a namespace fails if the Kernel global
name service is unavailable. An Instance without a namespace can still start.
The Instance runtime table holds board ownership and retirement claims. The
runtime-store worker monitors the owner of each claim and restores its
monitors after a restart. The board keeps its claim through Registry replacement.

Named Instances start their own Runner. A standalone AgentServer uses a Runner
that the host supplies. The host can supervise `Jido.Telemetry.AI` for logs
and spans and `Jido.Persistence.ETS` for in-memory storage. The ETS owner
creates its tables on first use. Model execution gets ReqLLM request IDs
through an application handler and a reply address scoped to each call.

## Consequences

After Catalog discovery exits, two permanent children remain under
`Jido.Supervisor`. A Registry restart cannot release a namespace claimed by
a live Instance. The root supervisor owns a bounded table of Agent startup
errors. Callers can retrieve a reason after a failed activation exits or the
shared Registry restarts.

See the [implementation plan](../plans/2026-12-06-jido-startup-refactor.md).
