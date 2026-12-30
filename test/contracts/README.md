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
| `jido.id` | RFC 9562 UUIDv7 and deterministic UUIDv8 identity primitives | `test/contracts/jido/id.*` |
| `jido.error` | Shared error taxonomy and stable common codes | `test/contracts/jido/error.*` |
| `jido.joi` | Curated Zoi schema facade, lifecycle, static purity, and JSON Schema projection | `test/contracts/jido/joi.*` |
| `jido.joi.adapter` | Static schema imports and parity with native Joi | `test/contracts/jido.joi/adapter.*` |
| `jido.expr` | Closed expression grammar, operations, host traversal, and resource limits | `test/contracts/jido/expr.*` |
| `jido.trace` | Primitive W3C Trace values | `test/contracts/jido/trace.*` |
| `jido.trace.context` | Process and task Trace propagation | `test/contracts/jido.trace/context.*` |
| `jido.codec` | Portable values and trusted Catalog reference codecs | `test/contracts/jido/codec.*` |
| `jido.codec.compiler` | Primitive codec compiler and owner-neutral document limits | `test/contracts/jido.codec/compiler.*` |
| `jido.codec.term` | Strict BEAM-storage term validation and bounded diagnostic paths | `test/contracts/jido.codec/term.*` |
| `jido.catalog` | Passive registered-value identity and inert reference lookup | `test/contracts/jido/catalog.*` |
| `jido.catalog.discovery` | Offline bundled codec selection and application-wide Catalog discovery | `test/contracts/jido.catalog/discovery.*` |
| `jido.signal` | CloudEvents 1.0 Signal envelope, context, wire codec, and boundary sanitization | `test/contracts/jido/signal.*` |
| `jido.signal.routing` | Signal Catalog registration, route validation, pattern matching, and Router state | `test/contracts/jido.signal/routing.*` |
| `jido.signal.delivery` | Local Signal Bus publication, durable subscriptions, and synchronous Dispatch | `test/contracts/jido.signal/delivery.*` |
| `jido.conversation` | Portable revisioned Session lifecycle and Agent state validation | `test/contracts/jido/conversation.*` |
| `jido.thread` | Thread and Entry sequence rules and portable maps | `test/contracts/jido/thread.*` |
| `jido.action` | Compile-time `use Jido.Action` metadata, validation helpers, and authoring contracts | `test/contracts/jido/action.*` |
| `jido.action.inline` | Embedded inline Action header parsing, target compilation, and inert owner lookup | `test/contracts/jido.action/inline.*` |
| `jido.action.output` | Explicit non-map `Jido.Action.Output` envelopes (`raw` and `preserve`) | `test/contracts/jido.action/output.*` |
| `jido.action.validation` | Action parameter/output validation, defaults, and shape preservation | `test/contracts/jido.action/validation.*` |
| `jido.instruction` | Portable Action/Flow invocation structs, templates, and shared compile-time config | `test/contracts/jido/instruction.*` |
| `jido.flow` | Portable Flow graphs, DSL/Map authoring, codecs, defaults, refs, and preparation | `test/contracts/jido/flow.*` |
| `jido.flow.builder` | Pipe defaults and assembly of Flow data | `test/contracts/jido.flow/builder.*` |
| `jido.flow.inline` | Embedded inline Flow host compilation, clean lexical scope, and inert owner lookup | `test/contracts/jido.flow/inline.*` |
| `jido.execution` | Flow compilation to Runic, in-memory execution, waits, handoffs, and result projection | `test/contracts/jido/execution.*` |
| `jido.execution.action_boundary` | Action execution boundary, callback containment, and shared input/output validation | `test/contracts/jido.execution/action_boundary.*` |
| `jido.instance` | Jido instance supervision, namespace, options, Address routing, Mesh placement, and the keyed `Jido.Cluster` manager | `test/contracts/jido/instance.*` |
| `jido.agent` | Agent model, authoring, validation, logical topology, and edits | `test/contracts/jido/agent.*` |
| `jido.agent_evaluation` | Pure Agent evaluation and candidate production | `test/contracts/jido/agent_evaluation.*` |
| `jido.agent_server` | Serialized Turn lifecycle, admission, effects, and core runtime | `test/contracts/jido/agent_server.*` |
| `jido.agent_server.plugin_runtime` | Live generic Plugin hosting | `test/contracts/jido.agent_server/plugin_runtime.*` |
| `jido.agent_server.composition` | Runtime child and connection resources | `test/contracts/jido.agent_server/composition.*` |
| `jido.agent_server.durable_turn` | Durable Flow progress, waits, and receipts | `test/contracts/jido.agent_server/durable_turn.*` |
| `jido.durable` | Direct durable Flow admission, deadlines, and checkpoint reads | `test/contracts/jido/durable.*` |
| `jido.durable.debugging` | Committed progress, wait decisions, discovery and component limits | `test/contracts/jido.durable/debugging.*` |
| `jido.persistence` | Records, snapshots, adapters, storage operations, and revisions | `test/contracts/jido/persistence.*` |
| `jido.plugin` | Generic Plugin SDK and callback contracts | `test/contracts/jido/plugin.*` |
| `jido.telemetry` | Core semantic events, metrics, logs, and debug overrides | `test/contracts/jido/telemetry.*` |
| `jido.telemetry.open_telemetry` | Optional OpenTelemetry spans and carrier mapping | `test/contracts/jido.telemetry/open_telemetry.*` |
| `jido.plugin.audit` | Bundled Audit Plugin behavior | `test/contracts/jido.plugin/audit.*` |
| `jido.plugin.behavior_tree` | Bundled Behavior Tree Plugin behavior | `test/contracts/jido.plugin/behavior_tree.*` |
| `jido.plugin.bus` | Bundled Bus Plugin behavior | `test/contracts/jido.plugin/bus.*` |
| `jido.plugin.blackboard` | Shared board ownership, revisions, and Plugin effects | `test/contracts/jido.plugin/blackboard.*` |
| `jido.plugin.fsm` | Bundled FSM authoring, route control, and state | `test/contracts/jido.plugin/fsm.*` |
| `jido.plugin.membership` | Local round order and sender checks | `test/contracts/jido.plugin/membership.*` |
| `jido.plugin.regulator` | Control packs, trusted repairs and recurring verification | `test/contracts/jido.plugin/regulator.*` |
| `jido.plugin.open_workflow` | OWS compilation and Agent Flow routes | `test/contracts/jido.plugin/open_workflow.*` |
| `jido.plugin.statechart` | SCXML compilation and Agent chart sessions | `test/contracts/jido.plugin/statechart.*` |
| `jido.plugin.ecto_state` | Optional Ecto row state for Agents | `test/contracts/jido.plugin/ecto_state.*` |
| `jido.plugin.timer` | Bundled Timer Plugin behavior | `test/contracts/jido.plugin/timer.*` |
| `jido.plugin.sensor_manager` | Bundled SensorManager Plugin behavior | `test/contracts/jido.plugin/sensor_manager.*` |

Retired AgentServer profiles: `jido.agent_server.activation`,
`jido.agent_server.effects`, `jido.agent_server.durable`, and
`jido.agent_server.handoff` contain only retired obligations and remain in
`test/contracts/jido.agent_server/` solely as historical records (matching
`AGENTS.md` and `components.md`).

### Dependency rules

- `jido.agent_server` uses `jido.agent_evaluation`, `jido.instance`, and its
  active AgentServer subcomponents (`composition`, `durable_turn`,
  `plugin_runtime`).
- `jido.agent_server.durable_turn` uses `jido.persistence`.
- `jido.durable` uses the instance Runner and Persistence checkpoint store.
- `jido.conversation` uses `jido.thread`.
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
    action.obligations.md
    agent.obligations.md
    agent.decisions.yml
    agent.survivors.yml
    agent_evaluation.obligations.md
    agent_reference.obligations.md
    agent_server.obligations.md
    application.obligations.md
    catalog.obligations.md
    codec.obligations.md
    conversation.obligations.md
    durable.obligations.md
    error.obligations.md
    execution.obligations.md
    expr.obligations.md
    flow.obligations.md
    id.obligations.md
    instance.obligations.md
    instruction.obligations.md
    joi.obligations.md
    persistence.obligations.md
    plugin.obligations.md
    signal.obligations.md
    telemetry.obligations.md
    thread.obligations.md
    trace.obligations.md
  jido.plugin/
    audit.obligations.md
    behavior_tree.obligations.md
    blackboard.obligations.md
    bus.obligations.md
    definition.obligations.md
    ecto_state.obligations.md
    fsm.obligations.md
    regulator.obligations.md
    sensor_manager.obligations.md
    statechart.obligations.md
    timer.obligations.md
  jido.agent_server/
    composition.obligations.md
    durable_turn.obligations.md
    plugin_runtime.obligations.md
    # retired historical records: activation, durable, effects, handoff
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
    structured_calls.obligations.md
    tools.obligations.md
    turn.obligations.md
  jido.catalog/
    discovery.obligations.md
  jido.codec/
    compiler.obligations.md
    term.obligations.md
  jido.execution/
    action_boundary.obligations.md
  jido.flow/
    builder.obligations.md
    inline.obligations.md
  jido.signal/
    delivery.obligations.md
    routing.obligations.md
  jido.telemetry/
    open_telemetry.obligations.md
  jido.trace/
    context.obligations.md
```

The first directory segment and the record name form the component ID. For
example, `jido.trace/context.obligations.md` defines `jido.trace.context`.

## Active boundaries

`jido.id` owns RFC 9562 UUIDv7 generation, recognition, timestamp extraction,
and byte-order comparison, plus deterministic UUIDv8 formatting.

`jido.joi` owns the curated Zoi schema facade, the parse/initialize/validate
data lifecycle, stored-schema safety rules, static schema purity checks, and
JSON Schema required-field projection.

`jido.expr` owns the inert expression AST (`Jido.Expr.Operation`), closed
grammar and operator semantics, host leaf callbacks, and bounded resource
limits.

`jido.codec` owns runtime versioned-document routing (`Jido.Codec`,
`Jido.Codec.Contract`), portable JSON value encoding (`Jido.Codec.Value`), and
trusted Catalog reference encoding (`Jido.Codec.Reference`) in `value_model`.
`jido.codec.compiler` owns the primitive codec compiler, owner-neutral
complete-document resource limits, encoder protocol, internal index, and
diagnostics (`Jido.Codec.Compiler`, `Document`, `Encoder`, `Error`, `Index`,
`Issue`) in `primitives`. `jido.codec.term` owns strict BEAM-storage term
validation and bounded diagnostic paths in `primitives`.

`jido.catalog` owns passive immutable registration and inert reference lookup
in `value_model`. `jido.catalog.discovery` owns application-wide manifest
collection, publication, and offline bundled codec selection in `composition`.

`jido.signal` owns the CloudEvents 1.0 Signal envelope, typed `use Jido.Signal`
definitions, flat extension context attributes, canonical wire codecs, and
bounded boundary sanitization in `value_model`. `jido.signal.routing` owns
`Jido.Signal.Catalog` registration and immutable `Jido.Signal.Router` route
validation, precedence, and inspection in `definitions`. `jido.signal.delivery`
owns local `Jido.Signal.Bus` publication and durable subscriptions plus
synchronous `Jido.Signal.Dispatch` delivery adapters in `live_runtime`.

`jido.conversation` owns portable revisioned `Jido.Session` lifecycle,
encoding, and Agent state validation in `value_model`. `jido.thread` owns
ordered append-only `Jido.Thread` and `Jido.Thread.Entry` history and portable
maps in `value_model`. AI model-message projection stays in
`jido.ai.conversation`.

`jido.action` owns `use Jido.Action` authoring, metadata, and generated
validation helpers in `definitions`. `jido.action.output` owns explicit
non-map `Jido.Action.Output` envelopes (`raw` and `preserve`),
`jido.action.validation` owns parameter and output schema validation, and
`jido.action.inline` owns embedded inline Action parsing, compilation, and
inert owner lookup, all in `definitions`.

`jido.instruction` owns portable `Jido.Instruction` invocation values,
templates, resolution, and the shared compile-time `Jido.Instruction.Config`
and `Jido.Instruction.Compiler` support in `definitions`.

`jido.flow` owns portable `Jido.Flow` work graphs, DSL and Map authoring,
value codecs, defaults, refs, and static preparation in `definitions`.
`jido.flow.builder` owns pipeline defaults and assembly of Flow data in `definitions`.
`jido.flow.inline` owns embedded inline Flow compilation and inert owner
lookup in `definitions`.

`jido.execution` owns Runic compilation, in-memory Flow and Action execution,
scheduler policy/deadline/concurrency propagation, waits, handoffs, and result
projection in `execution`. `jido.execution.action_boundary` owns the Action
callback execution boundary, failure containment, and shared runtime
input/output validation in `execution`.

`jido.plugin` owns only the generic Plugin interface. Each bundled Plugin has
its own `jido.plugin.*` component. Agent evaluation and AgentServer runtime
behavior have separate owners.

`jido.plugin.timer` owns timer definitions, reconciliation, generations,
occurrence identity, clock rules, and future-timer recovery. It does not own
durable business delivery or acknowledgement.

`jido.agent` owns Agent definitions and instances, state schemas, the Agent
DSL, static logical topology, fixed extension contributions, the Agent document
codec adapter, and safe Agent views. It uses shared Codec, Catalog, Document,
Value, and Discovery behavior from `Jido.Codec` and `Jido.Catalog`. It does not
own pure evaluation, Agent Addresses, AgentServer lifecycle, Directive dispatch,
persistence, or bundled Plugin runtime behavior.

`jido.agent_evaluation` owns pure route selection, executable evaluation,
candidate validation, Plugin preparation and reduction, and returned
Directives. It does not own live AgentServer state or effect dispatch.

`jido.agent_server` owns core request, admission, Turn, cancellation,
failure-policy, and bounded observation behavior. Its mutation profile includes
`Jido.AgentServer.Lifecycle`, the `Jido.AgentServer.Worker` state machine, and
its internal modules. Contract tests exercise the Worker through the public
`Jido.AgentServer` API. The former `jido.agent_server.activation`,
`jido.agent_server.effects`, `jido.agent_server.durable`, and
`jido.agent_server.handoff` profiles are retired; their historical records stay
under `test/contracts/jido.agent_server/`.

`jido.agent_server.plugin_runtime` owns live Plugin readiness, admission,
post-commit callbacks, outbound Signal preparation, Plugin Directive dispatch,
and runtime-root recovery. It does not own the generic Plugin SDK,
Agent evaluation, the commit, or durable storage.

`jido.agent_server.composition` owns child relationships, adoption, accepted
static topology member startup, local topology Buses, connection delivery, and
runtime child lifetime. It does not own pure topology validation, Plugin
callbacks, durable storage, or Turn evaluation.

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
