# ADR 0045 Keep Character data and Agent state in Jido

- Status: Proposed
- Date and last review: 2026-12-31

## Context

An application can use a persona without starting an Agent. A running
Agent needs a separate identity for each instance, deterministic changes,
checkpoint recovery and a limited profile for model calls. Loading two
applications that define `Jido.Character` makes module selection ambiguous.

## Decision

Move the [standalone API](../../lib/jido/character.ex) from
[jido_character at 051ecef](https://github.com/agentjido/jido_character/tree/051ecef)
into the capabilities layer of the existing Jido application. Keep its
validation and renderer behavior. Use `Jido.Id.uuid7/0` for new IDs.
The [Character contract](../../test/contracts/jido.plugin/character.obligations.md)
covers both standalone use and the [Plugin](../../lib/jido/character/plugin.ex).

A template contributes data to the same declaration as the DSL or a map.
Static Joi defaults cannot create a fresh ID or timestamp per instance.
Allow a stateful Plugin to supply a missing field through `init_state/1`
after Agent initialization. Skip this callback on validation and restore.
Use the [existing state ownership rule](0019-one-owner-for-agent-state-fields.md)
for changes and checkpoints. Standalone saves retain their own adapter.

AI reads only the prepared profile. It selects public history separately
and keeps current tool calls paired with their results. The optional Memory
integration stays in the [consumer](../../test/consumers/participant_context.exs).

## Consequences

No runtime dependency or Agent process is added. The existing standalone
package can remain installed in applications that do not use a core release
with Character. Applications that need both APIs must switch to one provider
in a single dependency change. Publish the [migration instructions](../../guides/built-in-plugins/character.md)
with core before changing downstream requirements. Retirement of the separate
package requires its own decision.
