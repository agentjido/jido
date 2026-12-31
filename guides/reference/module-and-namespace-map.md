# Module and Namespace Map

Use this page to find the first module for a task. Then open that module in the [API Reference](api-reference.html) for its functions, types, and options. For the stable function surface, see the [Public API Guide](public-api-reference.md).

Jido is one Mix project and one OTP application, `:jido`. The generated API Reference lists the documented API. Treat helper modules marked `@moduledoc false` as internal to Jido.

## Find a module by task

The "API Reference group" column gives the module group in the generated API Reference. See [Dependency layers](#dependency-layers) for the architectural rules.

| Task | Start with | API Reference group | Guide |
| --- | --- | --- | --- |
| Start a Jido instance in your supervision tree | `Jido` | Jido Instances | [Start a Jido Instance](../start-here/start-a-jido-instance.livemd) |
| Configure instances and tenant isolation | `Jido` | Jido Instances | [Instances and Tenants](../operations/configuration-and-tenant-isolation.md) |
| Define an Agent and its state schema | `Jido.Agent` | Agents and Agent Servers | [Define an Agent](../agents/define-and-instantiate-an-agent.livemd) |
| Route Signals to Agent handlers | `Jido.Agent` | Agents and Agent Servers | [Routes and Handlers](../agents/build-agent-routes.livemd) |
| Start, find, and stop a live Agent | `Jido` | Jido Instances | [Start and Address Agents](../agent-servers/start-and-address-live-agents.livemd) |
| Send a Signal to a live Agent and wait for the reply | `Jido.AgentServer` | Agents and Agent Servers | [Call, Cast, and Await](../agent-servers/send-signals-to-live-agents.livemd) |
| Read the committed Agent or its runtime status | `Jido.AgentServer` | Agents and Agent Servers | [Status and Snapshots](../agent-servers/status-and-history.md) |
| Write one unit of work | `Jido.Action` | Actions and Flows | [Actions](../actions/actions.md) |
| Bind an Action to its input and target | `Jido.Instruction` | Actions and Flows | [Instructions and Targets](../actions/instructions.md) |
| Connect work into a graph | `Jido.Flow` | Actions and Flows | [Flows](../flows/flows.md) |
| Assemble a Flow with pipes | `Jido.Flow.Builder` | Actions and Flows | [Authoring Runtime Data](../flow-data/authoring-runtime-data.md) |
| Run an Action or Flow without an Agent | `Jido.Exec` | Actions and Flows | [Execution](../flow-runtime/execution.md) |
| Define and build Signals | `Jido.Signal` | Signals | [Custom Signals](../signals/signals-and-custom-types.md) |
| Match Signal types to targets | `Jido.Signal.Router` | Signals | [Signal Routing](../signals/routing-and-router-dsl.md) |
| Send Signals to external targets | `Jido.Signal.Dispatch` | Signals | [Signal Dispatch Adapters](../signals/dispatch-adapters.md) |
| Publish Signals and subscribe to them | `Jido.Signal.Bus` | Signals | [Signal Bus](../signals/signal-bus-and-subscriptions.md) |
| Add a reusable capability to an Agent | `Jido.Plugin` | Plugins | [Plugin Design](../plugins/plugin-design.md) |
| Use a bundled timer, sensor, or Bus Plugin | `Jido.Plugin.Timer`, `Jido.Plugin.SensorManager`, `Jido.Plugin.Bus.Client` | Plugins | [Timers](../built-in-plugins/timers.livemd), [Managed Sensors](../built-in-plugins/managed-sensors.livemd), [Signal Bus Plugin](../built-in-plugins/signal-bus-plugin.livemd) |
| Use a bundled decision model | `Jido.BehaviorTree`, `Jido.Statechart`, `Jido.Plugin.FSM` | Plugins | [Behavior Trees](../built-in-plugins/behavior-trees.md), [Statecharts](../built-in-plugins/statecharts.md) |
| Give an Agent a persona | `Jido.Character`, `Jido.Character.DSL`, `Jido.Character.Plugin` | Plugins | [Character](../built-in-plugins/character.md) |
| Track replies from expected senders | `Jido.Plugin.Membership` | Plugins | [Membership](public-api-reference.md#jido-plugin-membership) |
| Share state between Agents | `Jido.Blackboard` | Plugins | [Shared Blackboard](../built-in-plugins/shared-blackboard.md) |
| Add model reasoning to an Agent | `Jido.AI.Agent` | AI Agents | [Graph-First AI Agents](../ai/graph-first-ai-agents.livemd) |
| Give a model tools | `Jido.AI` | AI Agents | [Tools and Toolsets](../ai/tools-skills-and-toolsets.livemd) |
| Save and restore Agents | `Jido.Persistence` | Persistence and Durability | [Storage Model](../storage/persistence-storage-model.md) |
| Select a storage adapter | `Jido.Persistence.Store` | Persistence and Durability | [Persistence Matrix](persistence-adapter-matrix.md) |
| Make Turns and Flows durable | `Jido.Durable` | Persistence and Durability | [Durable Turns and Flows](../durability/durable-turns-and-flows.livemd) |
| Inspect or export stored records | `mix jido.persistence.inspect`, `mix jido.persistence.export` | Persistence Tasks | [Storage Model](../storage/persistence-storage-model.md) |
| Validate data | `Jido.Joi` | Data and Contracts | [Jido.Joi Validation](../data/joi-validation.md) |
| Store versioned JSON documents | `Jido.Codec` | Data and Contracts | [Jido.Codec Documents](../data/versioned-documents.md) |
| Store JSON-safe Catalog references | `Jido.Codec.Reference` | Data and Contracts | [Catalog references](../data/portable-values-and-references.md#catalog-references) |
| List trusted definitions | `Jido.Catalog` | Data and Contracts | [Catalog and Discovery](../data/catalog.md) |
| Keep conversation history | `Jido.Session`, `Jido.Thread` | Data and Contracts | [Sessions and Threads](../data/sessions-and-threads.md) |
| Make identifiers | `Jido.Id` | Data and Contracts | [Identifiers and UUIDv7](../data/identifiers.md) |
| Match and return errors | `Jido.Error` | Data and Contracts | [Jido Error Contracts](../data/error-contracts.md) |
| Observe a running system | `Jido.Telemetry` | Telemetry and Tracing | [Telemetry Events](telemetry-event-reference.md) |
| Carry trace context across work | `Jido.Trace` | Telemetry and Tracing | [Trace Context](../data/trace-context.md) |
| Export metrics and spans | `Jido.Telemetry` | Telemetry and Tracing | [Metrics and OTel](../operations/metrics-and-open-telemetry.md) |

The API Reference also groups exceptions and deprecated APIs. Use those groups to find error structs and the replacement for a deprecated function.

## Dependency layers

The dependency layers control code dependencies in this repository. `.reach.exs` defines them, and `mix reach.check --arch` enforces them. A module can depend on modules in its own layer or in a lower layer. A module cannot depend on a higher layer.

You do not need the layers to call Jido. Use them when you contribute to Jido, or when you want to know which modules can run without a process.

| Layer, lowest first | Examples of modules in the layer |
| --- | --- |
| `primitives` | `Jido.Id`, `Jido.Joi`, `Jido.Expr`, `Jido.Error`, `Jido.Trace`, and the base Codec modules for terms, documents, encoders, and issues |
| `value_model` | `Jido.Signal`, `Jido.Session`, `Jido.Thread`, `Jido.Catalog`, and `Jido.Codec` with its contract, reference, and value modules |
| `definitions` | `Jido.Action`, `Jido.Flow`, `Jido.Instruction`, `Jido.Signal.Router`, and the Plugin configuration and specification modules |
| `execution` | `Jido.Exec`, `Jido.Trace.Context`, and the execution and OpenTelemetry Telemetry modules |
| `agent_domain` | `Jido.Agent` and `Jido.Plugin` with its context, init, and input modules |
| `live_runtime` | `Jido`, `Jido.AgentServer`, `Jido.AgentOwnership`, `Jido.Durable`, `Jido.Persistence`, `Jido.Signal.Bus`, `Jido.Signal.Dispatch`, `Jido.Telemetry`, and the persistence Mix tasks |
| `capabilities` | `Jido.AI`, `Jido.BehaviorTree`, `Jido.Blackboard`, `Jido.Statechart`, and the bundled `Jido.Plugin.*` components |
| `composition` | The OTP application module and `Jido.Catalog.Discovery` |

Two rules follow from this order:

- `Jido.Agent` cannot call `Jido.AgentServer`. An Agent is data. You can evaluate an Agent in a test without a process.
- A submodule can be in a different layer from its parent. For example, `Jido.Signal` is in `value_model`, and `Jido.Signal.Bus` is in `live_runtime`.

The layers and the API Reference groups are different. For example, the Signals group contains modules from `value_model`, `definitions`, and `live_runtime`.

## Process trees

### Application supervisor

The `:jido` application starts one supervisor, `Jido.Supervisor`, with the `:one_for_one` strategy. It attaches the default Telemetry handlers. Its children are:

```text
Jido.Supervisor (one_for_one)
├── Jido.GlobalRegistry (node-local directory, including default Signal Buses)
├── Jido.Exec.TaskSupervisor
└── Jido.Catalog.Discovery (startup task)
```

The `:max_exec_runs` application setting limits the children of `Jido.Exec.TaskSupervisor`. The default is 64. Children that this page does not name as public modules are private.

The application starts no Agents and no Jido instance. See [Application startup](../operations/configuration-and-tenant-isolation.md#application-startup) for the services a host can add to its own tree.

### Jido instance supervisor

Each Jido instance is a separate supervisor. You start one with `use Jido` and a child spec, or with `Jido.start_link/1`. Add the instance to your own supervision tree:

```elixir
children = [MyApp.Jido]
```

An instance supervisor uses the `:one_for_one` strategy. Its children are:

```text
MyApp.Jido (one_for_one)
├── Runic.Runner for the instance
├── Task.Supervisor (limit from :max_tasks, default 1_000)
├── Registration guard
├── Registry for Agent and Blackboard names
├── Runtime store
├── DynamicSupervisor for live Agents
└── Wake worker
```

With the `:cluster` option, an instance on a node that is not the home node starts only the runtime store. It routes Agent work to the home node. See [Instances and Tenants](../operations/configuration-and-tenant-isolation.md) for what an instance owns. See [Production Setup](../operations/production-configuration.md) for instance options.

## Related

- [API Reference](api-reference.html)
- [Public API Guide](public-api-reference.md)
- [Telemetry Events](telemetry-event-reference.md)
- [Persistence Matrix](persistence-adapter-matrix.md)
- [Jido Mental Model](../start-here/jido-mental-model.md)
