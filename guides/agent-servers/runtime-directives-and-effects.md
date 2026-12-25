# Runtime Effects

An AgentServer runs a Turn's Directives after it commits the Agent. This guide explains that order, lists what each built-in Directive does at runtime, and shows how to observe and handle effect failures.

[State and Directives](../agents/agent-results-and-directives.md) covers how an Action returns Directives. The examples here use an order Agent whose routes return the batch that each section needs.

```elixir
defmodule EffectsGuide.Notice do
  use Jido.Agent.Directive

  defstruct [:order_id, :label, :observer]
end

defmodule EffectsGuide.Notices do
  use Jido.Plugin

  @impl true
  def state_spec(_opts), do: {:notices, Jido.Joi.integer() |> Jido.Joi.default(0)}

  @impl true
  def directives(_opts), do: [EffectsGuide.Notice]

  @impl true
  def reduce(reduction, _opts) do
    count = Enum.count(reduction.directives, &match?(%EffectsGuide.Notice{}, &1))
    {:ok, reduction.plugin_state + count}
  end

  @impl true
  def dispatch(_runtime, %EffectsGuide.Notice{} = notice, context, _opts) do
    send(notice.observer, {:notice, notice.label, self(), context.state_version})

    receive do
      :finish -> :ok
    end
  end
end

defmodule EffectsGuide.Batch do
  use Jido.Action, name: "effects_guide_batch"

  @impl Jido.Action
  def run(_input, %{agent_state: state, batch: batch}) do
    {:ok, %{state | placed: state.placed + 1}, batch}
  end
end

defmodule EffectsGuide.Orders do
  use Jido.Agent, name: "effect_orders", plugins: [EffectsGuide.Notices]

  state do
    schema Jido.Joi.object(%{placed: Jido.Joi.integer() |> Jido.Joi.default(0)})
  end

  routes do
    signal_source "/orders"
    route "order.place", EffectsGuide.Batch, as: :place
  end
end

{:ok, _instance} = Jido.start(name: EffectsGuide.Jido)

place = fn server, batch ->
  Jido.AgentServer.call(server, EffectsGuide.Orders.place_signal!(%{}), context: %{batch: batch})
end

outbound = fn label -> Jido.Signal.new!("order.placed", %{label: label}, source: "/orders") end

start_orders = fn id, opts ->
  {:ok, server} = Jido.start_agent(EffectsGuide.Jido, EffectsGuide.Orders, [id: id] ++ opts)
  :ok = Jido.AgentServer.await_ready(server)
  server
end

# Effect outcomes are reported only through Telemetry.
observer = self()

:telemetry.attach(
  "effects-guide",
  [:jido, :agent_server, :effects, :stop],
  fn _event, measurements, metadata, _config ->
    send(observer, {:effects, metadata.status, measurements.directive_completed, measurements.directive_count})
  end,
  nil
)

effects_outcome = fn ->
  receive do
    {:effects, status, completed, total} -> {status, completed, total}
  after
    1_000 -> raise "the effects did not finish"
  end
end
```

## The commit comes first

A Turn with Directives follows this order:

1. **Validate.** The server checks the whole batch against the candidate Agent. Any problem fails the Turn, and nothing runs.
2. **Save.** With persistence on, the server saves the candidate.
3. **Commit.** The candidate becomes the Agent, and `agent_revision` rises by one.
4. **Reply.** `Jido.AgentServer.call/3` returns to the caller here, with `effects: :pending` in the `TurnResult`.
5. **Run hooks.** Plugin `after_commit/3` callbacks run.
6. **Run effects.** Directives run one at a time, in order.
7. **Finish.** The server reports the effect outcome and takes the next queued Turn.

`call/3` returns before step 7 finishes, so its return value says nothing about effects. Queued Turns wait for the effects to finish, which makes a later `call/3` a barrier for those effects. It is not a barrier for Turns those effects enqueue: an Emit that casts back to the Agent can run after that call.

Each effect runs in its own task under the server, so reads stay available. The Turn can no longer be cancelled: `Jido.AgentServer.cancel_turn/3` returns `{:error, :not_running}`. `Jido.AgentServer.quiesce/2` waits for the batch, with or without `active: :cancel`.

```elixir
orders = start_orders.("orders-1", [])

{:ok, %Jido.AgentServer.TurnResult{status: :committed, agent_revision: 1, effects: :pending}} =
  place.(orders, [
    Jido.Agent.Directive.emit(outbound.("first"), {:pid, target: self()}),
    Jido.Agent.Directive.emit(outbound.("second"), {:pid, target: self()})
  ])

for expected <- ["first", "second"] do
  receive do
    {:signal, %Jido.Signal{data: %{label: ^expected}}} -> :ok
  after
    1_000 -> raise "the effect did not run"
  end
end

{:ok, 2, 2} = effects_outcome.()
```

The Signal your process receives from a `:pid` dispatch arrives as `{:signal, signal}`. It carries the trace of the Turn, and its causation points at the Signal that started the Turn.

## Built-in Directives

These runtime Directives run after commit:

| Constructor | Effect | Rejected before commit when |
| --- | --- | --- |
| `Jido.Agent.Directive.emit/2` | Dispatches one Signal to its target. With no target, see [Where the output goes](../agents/route-transforms-and-forwards.md#where-the-output-goes). | The dispatch configuration is invalid: `:invalid_dispatch`. |
| `emit(signal, {:agent, name})` | Casts a Signal to a live child with that tag, or to all live members of a topology name. | The server has no activation, or the name is invalid or reserved. |
| `emit(signal, :parent)` | Casts a Signal to the parent. | The Agent has no parent: `:parent_not_found`. |
| `emit(signal, {:durable, target})` | Requests durable acceptance by a declared topology member or the parent. See [Durable Topology](../durability/durable-topology.md). | The target is not a declared durable destination. |
| `Jido.Agent.Directive.reply/1` | Sends one reply Signal to the caller. | The Signal has no causation. |

[Start and Transfer Child Agents](child-agents-and-adoption.md) shows how to start and stop request-scoped Agents from application code. To stop an Agent, call `Jido.stop_agent/3` or `Jido.AgentServer.stop/3` from application code. No Directive stops the server.

A Turn fails with `:too_many_directives` when its batch exceeds `:max_directives_per_turn`, which has a default of 1,000. A failure here is an ordinary pre-commit Turn failure: the `TurnResult` has `status: :failed`, the state does not change, and no effect runs.

```elixir
{:ok, %Jido.AgentServer.TurnResult{status: :failed, error: :parent_not_found}} =
  place.(orders, [Jido.Agent.Directive.emit(outbound.("no parent"), :parent)])

%{state: %{placed: 1}} = Jido.AgentServer.snapshot(orders).agent
```

## When an effect fails

A failed effect does not undo the commit, because the Agent had already changed. It stops the rest of the batch. The caller has already received a committed `TurnResult`.

Here the first dispatch targets a dead process, so the second never runs.

```elixir
dead = spawn(fn -> :ok end)
monitor = Process.monitor(dead)

receive do
  {:DOWN, ^monitor, :process, ^dead, _reason} -> :ok
after
  1_000 -> raise "the target did not exit"
end

failing = start_orders.("orders-2", [])

{:ok, %Jido.AgentServer.TurnResult{status: :committed, agent_revision: 1}} =
  place.(failing, [
    Jido.Agent.Directive.emit(outbound.("lost"), {:pid, target: dead}),
    Jido.Agent.Directive.emit(outbound.("never sent"), {:pid, target: self()})
  ])

{:error, 0, 2} = effects_outcome.()

%{last_outcome: %{status: :succeeded, committed?: true}} = Jido.AgentServer.status(failing)
%{state: %{placed: 1}} = Jido.AgentServer.snapshot(failing).agent
```

`Jido.AgentServer.Status` reports the Turn outcome in `last_outcome` and whether effects are still running in `effects`. It does not keep the effect outcome. Read it from the `[:jido, :agent_server, :effects, :stop]` Telemetry event. Its `status` metadata is one of these values:

| `status` | Meaning |
| --- | --- |
| `:ok` | Every effect ran. |
| `:error` | An effect returned an error or raised, or a Plugin hook failed. `directive_completed` counts the effects that ran before it. |
| `:timed_out` | The batch or hook deadline passed. The server killed the running effect. |
| `:indeterminate` | The server stopped during the effects, so some may have run. |

Jido does not retry effects. After a restart, the server does not run an interrupted batch again. See [Recovery Limits](../durability/recovery-and-effect-limits.md). For work that must eventually happen, record it in Agent state in the same Turn and let a later Signal retry it.

## Limits

| Option | Default | Limit |
| --- | --- | --- |
| `:max_directives_per_turn` | 1,000 | The batch size. `0` allows only an empty batch. |
| `:directive_timeout` | 5,000 ms | All Directives of one Turn together. It must be finite. |
| `:commit_timeout` | 5,000 ms | All Plugin `after_commit/3` callbacks of one Turn together. It must be finite. |

`:turn_timeout` does not apply after commit.

## Set a default dispatch

An `Emit` with no target goes to connections, then a topology parent, then the `:default_dispatch` option, and otherwise back to the Agent itself. A chain of Emits back to the Agent stops after 32 hops with a failed effect and a warning that names the Signal type and `:self_emit_limit`. `:default_dispatch` takes a Signal dispatch configuration. See [Signal Dispatch Adapters](../signals/dispatch-adapters.md).

```elixir
routed = start_orders.("orders-4", default_dispatch: {:pid, target: self()})

{:ok, %{status: :committed}} = place.(routed, [Jido.Agent.Directive.emit(outbound.("default"))])

receive do
  {:signal, %Jido.Signal{data: %{label: "default"}}} -> :delivered
after
  1_000 -> raise "the default dispatch did not run"
end

{:ok, 1, 1} = effects_outcome.()
```

## Run custom Directives

A custom Directive needs a Plugin that owns it, or the Turn fails with "Agent Directive has no owner". The Plugin chooses how it runs:

- With a `dispatch/4` callback, the Plugin runs it after commit. See [Custom Directives](../plugins/plugin-custom-directives.livemd). This is the standard form.
- With only `reduce/2`, the Plugin changes its own state when the Turn commits. The Directive has no runtime work. The server has no handler for it, so the effects stop event reports `:error`.

`dispatch/4` receives the Plugin's runtime process or `nil`, the Directive, a `Jido.Plugin.Context` with `phase: :directive`, and the Plugin's options. Return `:ok` to continue the batch. Any other result, or a raise, fails the effect and stops the batch.

The `Notices` Plugin above holds the effect open until it receives `:finish`, so you can see the state of a server in its effects stage.

```elixir
noticing = start_orders.("orders-5", [])
notice = %EffectsGuide.Notice{order_id: "o-1", label: "paid", observer: self()}

{:ok, %{status: :committed, turn_id: turn_id, effects: :pending}} = place.(noticing, [notice])
%{placed: 1, notices: 1} = Jido.AgentServer.snapshot(noticing).agent.state

effect =
  receive do
    {:notice, "paid", pid, 1} -> pid
  after
    1_000 -> raise "the Plugin did not dispatch"
  end

%{work_state: :running, active_turn_id: ^turn_id, effects: :pending} =
  Jido.AgentServer.status(noticing)

{:error, :not_running} = Jido.AgentServer.cancel_turn(noticing, turn_id)

send(effect, :finish)
{:ok, 1, 1} = effects_outcome.()
```

The `Notices` Plugin counted the Directive when the Turn committed, and `dispatch/4` ran it afterward. The dispatch work is outside the commit, like any other effect.

## Observe effects

The runtime emits `[:jido, :agent_server, :effects, :start]` and `[:jido, :agent_server, :effects, :stop]`, with the status and stage on the stop event. See [Telemetry and Tracing](../operations/telemetry-tracing-and-logs.md).

## Related

- [Post-Commit Work](../plugins/plugin-post-commit-work.md) explains Plugin hooks.
- [Status and Snapshots](status-and-history.md) describes the outcome fields.
