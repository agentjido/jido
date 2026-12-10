# ADR 0025 Lower Open Workflow to Jido Flow

- Status: Proposed
- Date: 2026-12-10

## Context

Open Workflow Specification 1.1.0 defines positional task scopes, named
destinations, jq expressions, and workflow-level data transforms. Jido has
acyclic Flows, normal component checkpoints, and Agent Plugin routes.

## Decision

Use an opt-in importer in the capabilities layer. Compile finite acyclic
control paths into Flow Choices and Actions. Use Reduce for the supported
single-task collection loop. Use Scope for a nested Flow with a failure
handler and for concurrent branches that select the first successful result.
The Flow Extension and the data importer use
the same lowering. The Plugin contributes a normal Agent route to the
compiled Flow module.

Keep workflow-specific expressions and directives in the capability. Use
the host jq subprocess for the experimental profile and a registered Jido
Action for each external call.

## Consequences

AgentServer keeps ownership of Turns, state commits, and Signal effects.
The compiler can reject unsupported destinations and features before a
Turn begins. The host cancels losing branch work and exposes only the
selected branch's effects. Scope is one checkpoint boundary. Durable recovery
inside an interrupted scope, retry policies, OWS events, and jq behavior need
further checks for a conformance release.

- [Open Workflow guide](../../guides/built-in-plugins/open-workflow.md)
- [Open Workflow obligations](../../test/contracts/jido.plugin/open_workflow.obligations.md)
- [OWS 1.1.0](https://github.com/open-workflow-specification/specification/releases/tag/v1.1.0)
