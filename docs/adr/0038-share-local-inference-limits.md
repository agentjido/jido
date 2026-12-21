# ADR 0038 Reserve model attempts for one local run

Status — Proposed, 2026-12-21

## Context

Independent requests can see the same remaining allowance. A Flow
deadline bounds time and request limits bound a single request. A
coordinator that only counts completed steps misses internal attempts.

## Decision

Use `Jido.Plugin.InferenceBudget` for shared limits. An Agent declaration
requires a binding. Standalone Flows and other Agents opt in through
execution context. `Jido.AI.InferenceAttempt` invokes the built-in Plugins
for each prepared request. A Turn can contain several attempts. The hook
passes the original request and the current client options separately.

Scope a process to an explicit callback. Pass its handle as execution
context. Reserve one attempt immediately before inference, release the
lock during the call and add usage on completion. Reuse request budget
checks and the usage counters. Keep the handle out of portable state.

## Consequences

Concurrent requests cannot spend the last call twice. An attempt that
fails still counts. Token and cost limits stop later work when usage
arrives. In-flight work can exceed a limit. The callback owns the local
lifetime, including any tasks it starts. A durable or distributed spending
policy needs a separate authority.

See [model budgets](../../guides/ai/budgets-and-usage.md) and the
[run tests](../../test/jido/ai/model_execution/run_budget_test.exs).
