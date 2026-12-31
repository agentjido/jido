# Jido V3 Component Map

This map shows three layers inside the `:jido` package and a fourth layer
for separate Jido packages. Each layer can use public contracts from the
layers below it. The tables describe product ownership.
[Reach](.reach.exs) defines the source dependency rules, and
[Covenant](test/contracts/README.md) records behavior and proof.

| Layer             | Where it ships    | Responsibility                                                       |
| ----------------- | ----------------- | -------------------------------------------------------------------- |
| 4. Extra Packages | Separate packages | Add integrations and capabilities through public Jido contracts.     |
| 3. Extensions     | `:jido`           | Provide bundled capabilities that applications can select.           |
| 2. Runtime        | `:jido`           | Define and run work. Manage Agents, state, persistence, and effects. |
| 1. Foundation     | `:jido`           | Provide shared primitives, portable values, and pure rules.          |

## Layer 1. Foundation

| Component                                    | Owns                                                                                                                                                                                       |
| -------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| [`Jido.Id`](docs/components/id.md)           | Identifier creation and validation.                                                                                                                                                        |
| [`Jido.Error`](docs/components/error.md)     | Shared error values and stable error codes.                                                                                                                                                |
| [`Jido.Joi`](docs/components/joi.md)         | Jido validation rules, schema inspection, and struct projection over Zoi.                                                                                                                  |
| [`Jido.Expr`](docs/components/expr.md)       | Portable expressions, parsing, evaluation, and limits.                                                                                                                                     |
| [`Jido.Trace`](docs/components/trace.md)     | Portable W3C trace values and causation (`primitives`). Its runtime context support (`Jido.Trace.Context`, Reach `execution`) is in Layer 2. |
| [`Jido.Codec`](docs/components/codec.md)     | Portable terms, values, references, and document codec contracts. Domain components supply their document codecs.                                                                          |
| [`Jido.Catalog`](docs/components/catalog.md) | Passive lookup of registered values by ID and version. Consumers check domain roles.                                                                                                       |
| [`Jido.Signal`](docs/components/signal.md)   | The portable Signal envelope, its context, and its wire format (`value_model`). [Router](docs/components/signal.md#router) and `Jido.Signal.Catalog` own matching, selectors, precedence, and exact `{type, dataschema}` definition lookup here (Reach `definitions`). Bus and Dispatch are in Layer 2. |
| [`Jido.Session`](docs/components/session.md) | Interaction identity, revision, and lifecycle. A Session contains a Thread.                                                                                                                |
| [`Jido.Thread`](docs/components/thread.md)   | Ordered, append-only history and its portable format.                                                                                                                                      |

## Layer 2. Runtime

| Component                                             | Owns                                                                                                                                                                                                                     |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| [`Jido.Action`](docs/components/action.md)            | One unit of work, including authoring, validation, and output.                                                                                                                                                           |
| [`Jido.Instruction`](docs/components/instruction.md)  | A portable Action or Flow invocation. Compiler and Config provide shared support for Action and Flow authoring.                                                                                                          |
| [`Jido.Flow`](docs/components/flow.md)                | The portable work graph, authoring, validation, and preparation.                                                                                                                                                         |
| [`Jido.Exec`](docs/components/exec.md)                | Compilation to Runic, in-memory execution, waits, and result projection. An Action uses the same path as a one-step Flow.                                                                                                |
| [`Jido.Durable`](docs/components/durable.md)          | Persisted Flow execution, continuations, and Signal input. A host can run a durable Flow without an Agent.                                                                                                               |
| [`Jido.Agent`](docs/components/agent.md)              | Fixed definitions, immutable instances, routes, candidate state, Directives, static topology, and Address values.                                                                                                        |
| [`Jido.AgentServer`](docs/components/agent_server.md) | One resident activation. It serializes Turns, commits complete Agent values, hosts Plugin processes, and runs effects.                                                                                                   |
| [`Jido`](docs/components/jido.md)                     | Instance supervision, logical Agent lifecycle, Address routing, and fixed-home clustering. `Jido.Instance.Mesh` provides experimental placement and member failover. `Jido.Cluster.InstanceManager` and `Jido.Cluster.Topology` map string keys to Mesh Addresses. Other `Jido.Instance` modules provide internal services. `Jido.AgentOwnership` is the public value for a fenced local activation relation. |
| [`Jido.Persistence`](docs/components/persistence.md)  | Durable records, byte stores, [Agent backends](test/contracts/jido.persistence/agent_backend.obligations.md), [execution storage](test/contracts/jido.persistence/execution_backend.obligations.md), and checkpoints.                                                                                             |
| [`Jido.Plugin`](docs/components/plugin.md)            | The generic extension contract for authoring, owned state, runtime callbacks, and persistence conversion.                                                                                                                |
| [`Jido.Telemetry`](docs/components/telemetry.md)      | Shared event normalization, metrics, logging, and span mapping. Feature owners define the events they emit.                                                                                                              |

Layer 2 also contains these parts of Layer 1 components:

- [`Jido.Signal.Bus`](docs/components/signal.md#bus) owns local subscriptions
  and delivery state. [`Jido.Signal.Dispatch`](docs/components/signal.md#dispatch)
  owns delivery adapters. Both remain Signal sub-components.
- [`Jido.Trace.Context`](lib/jido/trace/context.ex) carries trace context
  across processes and tasks (Reach `execution`). It is a Trace proof surface
  (`jido.trace.context`).
- [`Jido.Catalog.Discovery`](lib/jido/catalog/discovery.ex) collects static
  registrations and publishes the Catalog and private Codec index together.
  Discovery runs at the source composition boundary.

[`Jido.Application`](lib/jido/application.ex) is the package composition
root. It starts shared services and attaches telemetry handlers.

AgentServer has active Covenant obligations for
[Composition](test/contracts/jido.agent_server/composition.obligations.md),
[Durable Turn](test/contracts/jido.agent_server/durable_turn.obligations.md),
and [Plugin Runtime](test/contracts/jido.agent_server/plugin_runtime.obligations.md).
The former Activation, Effects, Durable Agent Coordination, and Handoff
profiles contain retired obligations. These areas all require the AgentServer
lifecycle and remain Covenant proof surfaces inside the single
[`Jido.AgentServer`](docs/components/agent_server.md) component rather than
separate sub-components.

The current proof records include
[Trace value and context](docs/adr/0013-telemetry-proof-ownership.md),
[Thread and Entry](docs/adr/0014-thread-proof-ownership.md), and
[direct durable execution](test/contracts/jido/durable.obligations.md).
Session revision now owns its own proof surface in
[`jido.conversation`](test/contracts/jido/conversation.obligations.md), while
AI projection owns
[`jido.ai.conversation`](test/contracts/jido.ai/conversation.obligations.md).

## Layer 3. Extensions

[`Jido.AI`](docs/components/ai.md) contributes Agent authoring, reasoning
Flows, model calls, tools, budgets, usage, and model-message projection.
Its eight reasoning sub-components are
[Adaptive](docs/components/ai.md#adaptive-sub-component),
[Algorithm of Thoughts](docs/components/ai.md#algorithm-of-thoughts-sub-component),
[Chain of Draft](docs/components/ai.md#chain-of-draft-sub-component),
[Chain of Thought](docs/components/ai.md#chain-of-thought-sub-component),
[Graph of Thoughts](docs/components/ai.md#graph-of-thoughts-sub-component),
[ReAct](docs/components/ai.md#react-sub-component),
[Tree of Thoughts](docs/components/ai.md#tree-of-thoughts-sub-component),
and [TRM](docs/components/ai.md#trm-sub-component).

The bundled Plugins below use the Layer 2 Plugin contract. Each row describes
one capability, including any related public facade or DSL. Applications can
select each capability independently of the other bundled Plugins. Some
capabilities require an Agent lifecycle.

| Bundled capability                                                         | Public entry or authoring surface                                        | Owns                                                                            |
| -------------------------------------------------------------------------- | ------------------------------------------------------------------------ | ------------------------------------------------------------------------------- |
| [Audit](test/contracts/jido.plugin/audit.obligations.md)                   | `Jido.Plugin.Audit`                                                      | Bounded committed audit records.                                                |
| [Bus](test/contracts/jido.plugin/bus.obligations.md)                       | `Jido.Plugin.Bus.Manager`, `Jido.Plugin.Bus.Client`, and the Bus DSL     | Agent-owned Bus resources and subscriptions.                                    |
| [FSM](test/contracts/jido.plugin/fsm.obligations.md)                       | `Jido.Plugin.FSM` and `state_machine`                                    | State-based route selection and transitions.                                    |
| [Character](test/contracts/jido.plugin/character.obligations.md) | `Jido.Character`, `Jido.Character.*` | Standalone characters, per-Agent state and the approved profile. |
| [Membership](test/contracts/jido.plugin/membership.obligations.md)         | `Jido.Plugin.Membership`                                                 | Expected senders, receipts and completion for one Agent per round.              |
| [Timer](test/contracts/jido.plugin/timer.obligations.md)                   | `Jido.Plugin.Timer`                                                      | Delayed, interval, and cron Signals.                                            |
| [Regulator](test/contracts/jido.plugin/regulator.obligations.md)         | `Jido.Regulator`, `Jido.Plugin.Regulator`                                 | Reusable checks and verified, authorized repairs.                              |
| [Sensor Manager](test/contracts/jido.plugin/sensor_manager.obligations.md) | `Jido.Plugin.SensorManager`                                              | Supervision and reconciliation of input sensors.                                |
| [Open Workflow](test/contracts/jido.plugin/open_workflow.obligations.md) | `Jido.OpenWorkflow`, `Jido.Plugin.OpenWorkflow` | OWS compilation and Agent Flow routes. |
| [Statechart](test/contracts/jido.plugin/statechart.obligations.md)         | `Jido.Statechart`, `Jido.Plugin.Statechart`                              | SCXML compilation and Agent chart sessions.                                     |
| [Behavior Tree](test/contracts/jido.plugin/behavior_tree.obligations.md)   | `Jido.BehaviorTree`, `Jido.BehaviorTree.DSL`, `Jido.Plugin.BehaviorTree` | Standalone tree ticks and Agent tree execution.                                 |
| [Shared Blackboard](test/contracts/jido.plugin/blackboard.obligations.md)  | `Jido.Blackboard` and `Jido.Plugin.Blackboard` Server and Client modules | Shared board ownership, revision-checked updates, and optional durable records. |
| [Ecto State](test/contracts/jido.plugin/ecto_state.obligations.md)         | `Jido.Plugin.EctoState` and `ecto` authoring                             | Optional Ecto-backed Agent fields and version-checked writes.                   |

## Layer 4. Extra Packages

Extra packages ship and release independently of `:jido`. Examples include
Jido Chat for messaging and channel adapters, Jido MCP for protocol
integration, and Jido Realm for Agent workspaces. Each package owns its
public contract and release. The
[workspace map](../../docs/reference/workspace-map.md) lists repository
families and exceptions.

## Component classification

A component owns one stable public capability. A sub-component is an
independently usable subsystem with a public entry point, distinct invariants,
and useful behavior without its parent component's primary object or lifecycle,
rather than an internal phase, datatype, or proof partition. For bundled
Plugins, this map checks independent adoption of the capability through the
common Plugin host.

A proof surface is a part of a component's behavior with direct Covenant
evidence. A component can have several proof surfaces. Internal parts support
the contract. Namespace depth, the number of modules, and the number of
Covenant records can help locate boundaries.

The proposed package inventory contains **22 top-level components** and
**20 sub-components**. Signal owns three, Plugin groups nine bundled
capabilities, and AI owns eight. The checklist records review evidence
separately from classification.
