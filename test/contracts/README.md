# Covenant contracts

This directory is the one root for Covenant obligations, decision records,
survivor ledgers, and generated obligation coverage. Executable tests can stay
in their feature test directories. They bind to a component with
`Covenant.Case`.

## Component register

Status: All active Covenant components are realigned to `jido.*` IDs and
single-Reach-layer ownership (`mix jido.covenant.align`).

All active component IDs start with `jido.`. `jido.durable` covers direct Flow
execution. The AgentServer contracts cover persisted Agent Turns.

A component is active only when it has an `obligations.md` file and passing
tests with its obligation tags.

| Component | Purpose | Contract area |
| --- | --- | --- |
| `jido.instance` | Jido instance supervision, namespace, options, and Address routing | `test/contracts/jido/instance.*` |
| `jido.agent` | Agent model, authoring, validation, logical topology, and edits | `test/contracts/jido/agent.*` |
| `jido.agent_evaluation` | Pure Agent evaluation and candidate production | `test/contracts/jido/agent_evaluation.*` |
| `jido.agent_server` | Transient serialized Turn lifecycle | `test/contracts/jido/agent_server.*` |
| `jido.agent_server.activation` | Activation root, readiness, identity, and local recovery | `test/contracts/jido.agent_server/activation.*` |
| `jido.agent_server.effects` | Ordered post-commit effects | `test/contracts/jido.agent_server/effects.*` |
| `jido.agent_server.plugin_runtime` | Live generic Plugin hosting | `test/contracts/jido.agent_server/plugin_runtime.*` |
| `jido.agent_server.composition` | Runtime child and connection resources | `test/contracts/jido.agent_server/composition.*` |
| `jido.agent_server.durable` | Persistence-backed AgentServer state coordination | `test/contracts/jido.agent_server/durable.*` |
| `jido.agent_server.durable_turn` | Durable Flow progress, waits, and receipts | `test/contracts/jido.agent_server/durable_turn.*` |
| `jido.durable` | Direct durable Flow admission, deadlines, and checkpoint reads | `test/contracts/jido/durable.*` |
| `jido.persistence` | Records, snapshots, adapters, storage operations, and revisions | `test/contracts/jido/persistence.*` |
| `jido.plugin` | Generic Plugin SDK and callback contracts | `test/contracts/jido/plugin.*` |
| `jido.telemetry` | Core semantic events, metrics, logs, and debug overrides | `test/contracts/jido/telemetry.*` |
| `jido.telemetry.open_telemetry` | Optional OpenTelemetry spans and carrier mapping | `test/contracts/jido.telemetry/open_telemetry.*` |
| `jido.trace` | Primitive W3C Trace values | `test/contracts/jido/trace.*` |
| `jido.trace.context` | Process and task Trace propagation | `test/contracts/jido.trace/context.*` |
| `jido.error` | Shared error taxonomy and stable common codes | `test/contracts/jido/error.*` |
| `jido.thread` | Thread and Entry sequence rules and portable maps | `test/contracts/jido/thread.*` |
| `jido.plugin.audit` | Bundled Audit Plugin behavior | `test/contracts/jido.plugin/audit.*` |
| `jido.plugin.bus` | Bundled Bus Plugin behavior | `test/contracts/jido.plugin/bus.*` |
| `jido.plugin.blackboard` | Shared board ownership, revisions, and Plugin effects | `test/contracts/jido.plugin/blackboard.*` |
| `jido.plugin.fsm` | Bundled FSM authoring, route control, and state | `test/contracts/jido.plugin/fsm.*` |
| `jido.plugin.statechart` | SCXML compilation and Agent chart sessions | `test/contracts/jido.plugin/statechart.*` |
| `jido.plugin.ecto_state` | Optional Ecto row state for Agents | `test/contracts/jido.plugin/ecto_state.*` |
| `jido.plugin.timer` | Bundled Timer Plugin behavior | `test/contracts/jido.plugin/timer.*` |
| `jido.plugin.sensor_manager` | Bundled SensorManager Plugin behavior | `test/contracts/jido.plugin/sensor_manager.*` |

### Dependency rules

- `jido.agent_server` uses `jido.agent_evaluation` and its AgentServer
  subcomponents.
- `jido.agent_server.activation` uses `jido.instance`.
- `jido.agent_server.durable` and `jido.agent_server.durable_turn` use
  `jido.persistence`.
- `jido.durable` uses the instance Runner and Persistence checkpoint store.
- Each `jido.plugin.*` bundled component uses `jido.plugin`.
- `jido.agent_evaluation` uses `jido.agent` and `jido.plugin`.
- `jido.telemetry` is best effort. An observation failure must not change
  consumer behavior.
- Each Covenant component owns modules from one Reach layer.
- A test can use lower Reach layers, but their modules do not enter the
  component's `modules:` ownership list.
- Each module has no more than one primary Covenant owner.

### Component change rules

1. Define obligations from supported behavior.
2. Move or split existing tagged tests. Do not copy complete suites.
3. Select behavior-bearing mutation targets with no unexplained overlap.
4. Activate a new component and retire the replaced obligation in the same
   change.
5. Keep production code line count neutral or lower during extraction.

See the
[`Covenant and Reach realignment plan`](../../docs/architecture/covenant-component-refactor-plan.md)
for the current audit, target register, and execution order.

## Layout

The configured record root is `test/contracts`. A component uses an
`obligations.md` file, a `decisions.yml` file, and, when needed, a
`survivors.yml` file. Tests can stay in any configured `test_paths` directory.

```text
test/contracts/
  README.md
  coverage.json
  jido/
    agent.obligations.md
    agent.decisions.yml
    agent.survivors.yml
    agent_evaluation.obligations.md
    error.obligations.md
    instance.obligations.md
    persistence.obligations.md
    plugin.obligations.md
    telemetry.obligations.md
  jido.plugin/
    audit.obligations.md
    bus.obligations.md
    timer.obligations.md
    sensor_manager.obligations.md
  jido.agent_server/
    activation.obligations.md
    composition.obligations.md
    durable.obligations.md
    durable_turn.obligations.md
    effects.obligations.md
    plugin_runtime.obligations.md
  jido.action/
    inline.obligations.md
    output.obligations.md
    validation.obligations.md
  jido.ai/
    agent_authoring.obligations.md
    conversation.obligations.md
    model_execution.obligations.md
    observability.obligations.md
    react.obligations.md
    strategies.obligations.md
    tools.obligations.md
    turn.obligations.md
  jido.catalog/
    discovery.obligations.md
  jido.codec/
    compiler.obligations.md
  jido.execution/
    action_boundary.obligations.md
  jido.flow/
    inline.obligations.md
```

The first directory segment and the record name form the component ID. For
example, `jido.agent_server/effects.obligations.md` defines
`jido.agent_server.effects`.

## Active boundaries

`jido.plugin` owns only the generic Plugin interface. Each bundled Plugin has
its own `jido.plugin.*` component. Agent evaluation and AgentServer runtime
behavior have separate owners.

`jido.plugin.timer` owns timer definitions, reconciliation, generations,
occurrence identity, clock rules, and future-timer recovery. It does not own
durable business delivery or acknowledgement.

`jido.agent` owns Agent definitions and instances, state schemas, the Agent
DSL, static logical topology, fixed extension contributions, the Agent document
codec adapter, and safe Agent views. It uses shared
Codec, Registry, Document, Value, and Discovery behavior from
`jido_action`. It does not own pure evaluation, Agent Addresses, AgentServer
lifecycle, Directive dispatch, persistence, or bundled Plugin runtime behavior.

`jido.agent_evaluation` owns pure route selection, executable evaluation,
candidate validation, Plugin preparation and reduction, and returned
Directives. It does not own live AgentServer state or effect dispatch.

`jido.agent_server` owns core request, admission, Turn, cancellation,
failure-policy, and bounded observation behavior. Its mutation profile includes
`Jido.AgentServer.Lifecycle`, the `Jido.AgentServer.Worker` state machine, and
its internal modules. Contract tests exercise the Worker through the public
`Jido.AgentServer` API.

`jido.agent_server.activation` owns the local OTP root, selected instance
registration, readiness publication, worker replacement, local checkpoints,
activation control records, and activation-owned child records. It does not
own Turn evaluation, durable storage, Plugin callback rules, or child behavior.

`jido.agent_server.effects` owns complete effect-batch admission, the
post-commit caller boundary, ordered Directive work, effect deadlines and task
settlement, outbound Signal preparation, built-in runtime Directives, and safe
post-commit error reporting. It does not own the commit, Plugin root behavior,
runtime child restart policy, or durable storage.

`jido.agent_server.plugin_runtime` owns live Plugin readiness, admission,
post-commit callbacks, outbound Signal preparation, Plugin Directive dispatch,
and runtime-root recovery. It does not own the generic Plugin SDK,
Agent evaluation, the commit, or durable storage.

`jido.agent_server.composition` owns child relationships, adoption, accepted
static topology member startup, local topology Buses, connection delivery, and
runtime child lifetime. It does not own pure topology validation, Plugin
callbacks, durable storage, or Turn evaluation.

`jido.agent_server.durable` owns explicit create and restore, required Agent
saves, durable recovery authority, portable save use, hibernation, persistent
idle policy, live snapshots, and upgrade coordination. It does not own record
formats, local checkpoints, or durable Flow progress and receipts.

`jido.agent_server.durable_turn` owns saved Flow Turn receipts, Runic graph
checkpoints, wait input receipts, wait resolution, Worker suspension, and
recovery of one persistent Flow execution. It does not own Agent record
formats, general Agent commits, transient Turn execution, or post-commit
effects.

`jido.persistence` owns adapter configuration, stable durable identity,
portable Agent records and snapshots, Plugin-owned state conversion,
revisions, tombstones, and built-in adapter conformance. It does not own live
AgentServer recovery, commit publication, durable Flow progress, or
backend-specific maintenance.

`jido.telemetry` owns the fixed metric catalog, semantic event lifecycle, safe
fields, bounded logs, and per-instance debug overrides. Feature layers own the
work that emits events. Host applications own reporter and SDK configuration.

`jido.telemetry.open_telemetry` owns the optional span and carrier mapping.
`jido.trace` owns the primitive W3C Trace representation. The separate
`jido.trace.context` profile covers context capture, restoration, and
propagation between processes and tasks.

`jido.error` owns the shared taxonomy, constructors, common-code registry,
retry classification, and bounded version-1 projection. It does not own Agent
or Plugin errors, domain failure conversion, adjacent-package error types, or
runtime retry and recovery policy.

## Gates

Run the complete obligation gate from the `jido` repository:

```sh
mix covenant.check
```

This command runs the configured test paths and writes
`test/contracts/coverage.json`.
The reported percentage is obligation coverage, not code coverage.

Run mutation analysis at an explicit component review checkpoint:

```sh
MIX_ENV=test mix covenant.mutate jido.agent --jobs 4 --seed 0 \
  --timeout 5000 --max-runtime 3600000
```

The Agent profile checks runtime and value modules. It does not mutate Spark
DSL declaration macros because invalid macro AST can stop the Elixir verifier
outside the test process. The authoring suite checks the generated DSL output.
