# Jido Usage Rules

## Intent
Build reliable multi-agent systems by keeping decision logic pure and runtime effects explicit.
<!-- package.jido.pure_cmd package.jido.runtime_separation -->

## Core Contracts
- Handle all three `cmd/2` results: `{:ok, agent, directives}`, `{:handoff, candidate, instruction, directives}`, or `{:error, reason}`. For a terminal Flow Handoff, `cmd/2` validates the successor without running it.
- Keep agent logic pure; directives describe external effects only.
- Use `Jido.Joi` schemas (built on Zoi) for agent state, Actions, Plugins, and Signals.
- Preserve tagged tuple and structured error contracts at public boundaries.
- Use AgentServer/runtime modules for process concerns, not agent module internals.

## Library Author Patterns
- Author actions for domain behavior; let agents orchestrate state + directive emission.
- Declare fixed members with Agent topology and start request-scoped Agents with `Jido.start_agent/3`, not ad-hoc child tracking.
- Use signals for cross-agent communication instead of direct process coupling.
- Keep plugin/sensor concerns isolated and composable.

## QA Patterns
- Start with pure `cmd/2` tests, then add AgentServer integration tests.
- Start an isolated Jido instance per runtime test and prefer await/polling assertions over fixed sleeps.
- Run `mix quality` and coverage checks before release.

## Avoid
- Embedding runtime side effects directly in core state transition code.
- Using directives as a hidden state-mutation mechanism.
- Tight coupling between unrelated agent modules.

## References
- `README.md`
- `guides/`
- `AGENTS.md`
- https://hexdocs.pm/jido
- https://hexdocs.pm/usage_rules/readme.html#usage-rules
