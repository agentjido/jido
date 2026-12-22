# Agent Lifecycle

This guide explains the processes behind a live Agent, what happens when one fails, and why an Agent stops. It ends with the full list of startup options.

## The process tree

A Jido instance is a supervisor. Each Agent you start runs in its own activation under that instance.

```text
MyApp.Jido                     instance supervisor
|- Runner, Task supervisor, Registry, registration guard, runtime store
`- Agent supervisor            DynamicSupervisor
   `- activation               Supervisor, one per Agent
      |- AgentServer worker    runs Turns, answers reads
      |- owned child Agents    their own activations, under a DynamicSupervisor
      `- Plugin runtimes and topology buses
```

The worker is the PID you get from `Jido.start_agent/3`. Read `Jido.AgentServer.status(pid).agent_activation_id` to identify the activation across worker restarts.

The activation uses the OTP `:rest_for_one` strategy. A worker restart preserves healthy Plugin runtimes. A Plugin supervisor restart also replaces the worker.

## Startup and readiness

`Jido.start_agent/3` returns when the worker is registered. Two steps can still be in progress: restoring saved state, and starting Plugin runtimes and topology members. During them, check `ready?` in `Jido.AgentServer.status/2` before you send work.

Call `Jido.AgentServer.await_ready/2` before you send work. It returns `:ok` when the server is ready. If startup fails, the worker stops with `{:shutdown, reason}`, and `await_ready/2` returns `{:error, reason}`. A caller timeout does not stop startup.

`:readiness_timeout` bounds Plugin startup, and `:persistence_timeout` bounds the restore. Each has a default of 5,000 ms. On expiry, the worker stops with `{:shutdown, :readiness_timeout}` or `{:shutdown, :persistence_timeout}`.

## Recover from a crash

When a worker exits abnormally, its activation starts a new one. The new worker loads the last committed Agent and revision, so a crash cannot lose a commit. An Agent with no persistence loads them from a checkpoint held by the activation. An Agent with persistence loads them from its store.

```elixir
defmodule LifecycleGuide.Counter do
  use Jido.Agent, name: "shelf_counter"

  state do
    schema Jido.Joi.object(%{count: Jido.Joi.integer() |> Jido.Joi.default(0)})
  end

  routes do
    signal_source "/shelves"

    route "shelf.add", as: :add do
      action _input, schema: Jido.Joi.object(%{}), context: context do
        {:ok, %{context.agent_state | count: context.agent_state.count + 1}}
      end
    end

    route "shelf.refuse", as: :refuse do
      action _input, schema: Jido.Joi.object(%{}), context: _context do
        {:error, Jido.Error.execution_error("shelf is locked")}
      end
    end
  end
end

{:ok, _instance} = Jido.start(name: LifecycleGuide.Jido)
{:ok, counter} = Jido.start_agent(LifecycleGuide.Jido, LifecycleGuide.Counter, id: "shelf-1")
:ok = Jido.AgentServer.await_ready(counter)
{:ok, %{status: :committed}} = Jido.AgentServer.call(counter, LifecycleGuide.Counter.add_signal!(%{}))

activation = Jido.AgentServer.status(counter).agent_activation_id
monitor = Process.monitor(counter)
Process.exit(counter, :kill)

receive do
  {:DOWN, ^monitor, :process, ^counter, :killed} -> :ok
after
  1_000 -> raise "the worker did not exit"
end

replacement =
  Enum.find_value(1..100, fn _attempt ->
    Process.sleep(10)

    case Jido.whereis_agent(LifecycleGuide.Jido, "shelf-1") do
      pid when is_pid(pid) and pid != counter -> pid
      _not_ready -> nil
    end
  end)

:ok = Jido.AgentServer.await_ready(replacement)
%{agent: %{state: %{count: 1}}, agent_revision: 1} = Jido.AgentServer.snapshot(replacement)
^activation = Jido.AgentServer.status(replacement).agent_activation_id
```

A worker restart has these effects:

- The Turn in progress is lost, and Jido stops its execution before the new worker takes any work. A durable Flow Turn resumes instead. See [Durable Turns and Flows](../durability/durable-turns-and-flows.livemd).
- Queued casts are lost. Callers waiting on the old process exit, and `Jido.AgentServer.await/2` returns an error. Send those requests again.
- Owned children stop, and their tags are released. Independent children keep running and stay attached.
- Closed admission carries over.

An activation allows 3 restarts in 5 seconds. Past that limit, it exits with `:shutdown`. An Agent started with `Jido.start_agent/3` is then gone until you start it again.

A worker that exits with `:normal`, `:shutdown`, or `{:shutdown, reason}` is not restarted, and its activation stops with it.

## Handle failed Turns

Check the result of each accepted Turn. A failed Turn leaves the last
committed Agent state in place. The caller decides whether to retry or stop.
A request can also fail before admission. In that case the call returns
`{:error, reason}`.

```elixir
refuse = LifecycleGuide.Counter.refuse_signal!(%{})
{:ok, %{status: :failed, error: error}} = Jido.AgentServer.call(replacement, refuse)
%{agent: %{state: %{count: 1}}, agent_revision: 1} = Jido.AgentServer.snapshot(replacement)
Jido.Error.to_map(error)
```

## Stop an Agent

| Function | Effect |
| --- | --- |
| `Jido.stop_agent/3` | Stops an Agent in the named instance by PID or ID. It returns `{:error, :not_found}` when the Agent is absent or belongs to another instance. |
| `Jido.resolve_agent/2`, then `Jido.stop_agent/3` | Resolves an Address and stops its current local activation. |
| `Jido.AgentServer.stop/3` | Stops any server. The default reason is `:shutdown` and the default wait is 5,000 ms. A reason other than `:normal`, `:shutdown`, or `{:shutdown, term}` becomes `{:shutdown, reason}`. |
| Instance idle timeout | A persistent Agent saves and stops. See [Hibernate and Thaw](hibernate-thaw-and-activate.md). |
| `Jido.stop/1` | Stops the instance and all its Agents. |

`Jido.AgentServer.stop/3` closes admission, rejects queued requests, and lets
accepted work finish. It captures the final committed snapshot and returns it
after the activation exits. If the drain budget expires, stop returns
`{:error, :quiesce_timeout}` and admission stays closed. An Action in a Turn
gets `{:error, :reentrant_turn}` from `stop/3`.

## Why a worker stopped

Monitor the worker to read its exit reason. All of these reasons except the last end the activation.

| Exit reason | Cause |
| --- | --- |
| `:normal`, `:shutdown` | A stop request. |
| `{:shutdown, :idle_timeout}` | The idle budget ran out with `idle_policy: :stop`. |
| `{:shutdown, :hibernate}` | A hibernation save succeeded. |
| `{:shutdown, :parent_down}` | The parent stopped, and the policy is `on_parent_exit: :stop`. |
| `{:shutdown, :readiness_timeout}`, `{:shutdown, :persistence_timeout}`, `{:shutdown, :plugin_start_failed}` | Startup did not finish. |
| `{:shutdown, reason}` from startup | A restore or Plugin error, such as `:not_found`. |
| `{:shutdown, :execution_lifecycle_failed}` | The runtime lost track of a Turn: its execution, the Runner, the instance, or a required durable save. |
| `{:shutdown, :effect_lifecycle_failed}` | An effect task died, or a composition change did not become ready. |
| `{:shutdown, :orphan_dispatch_failed}`, `{:shutdown, :orphan_dispatch_timeout}` | The orphan Signal could not be sent. |
| `{:durable_worker_lost, reason}` | The execution of a durable Turn was lost. This is an abnormal exit, so the activation restarts the worker and recovers the Turn. |

## Run under your own supervisor

`Jido.AgentServer.child_spec/1` puts a complete activation under your own supervisor. Pass `:jido` to register it in an instance. The supervisor's child is the activation, so look up the worker by ID.

```elixir
invoice_counter = LifecycleGuide.Counter.instantiate!(id: "shelf-4")

{:ok, _supervisor} =
  Supervisor.start_link([{Jido.AgentServer, agent: invoice_counter, jido: LifecycleGuide.Jido}],
    strategy: :one_for_one
  )

worker = Jido.whereis_agent(LifecycleGuide.Jido, "shelf-4")
:ok = Jido.AgentServer.await_ready(worker)
```

## Start an Agent under supervision

Use `Jido.start_agent/3` to start a registered Agent. If an application supervisor owns the Agent, add the child spec from `Jido.AgentServer.child_spec/1` to that supervisor. The child spec starts a complete activation.

## Startup options

`Jido.start_agent/3` takes `:id`, `:state`, and the options below. The instance's `:agent_server` option sets the defaults for the runtime options. Unknown or duplicate keys return a `Jido.Error.ValidationError`.

| Option | Default | Meaning |
| --- | --- | --- |
| `:agent` | Required | The Agent instance. `Jido.start_agent/3` sets it. |
| `:jido` | `nil` | The instance. `Jido.start_agent/3` sets it. |
| `:partition` | `nil` | A nonempty string that separates IDs in an instance. |
| `:name` | `nil` | An OTP name for the worker: an atom, `{:global, term}`, or `{:via, module, term}`. |
| `:runner` | The instance's Runner | A named Runic Runner. With `:jido`, it can only name the instance's own Runner. |
| `:turn_timeout` | 60,000 ms | The bound from Turn start to commit. Also configurable with `config :jido, Jido.AgentServer`. |
| `:exec_opts` | `[]` | Execution settings. See [Admission and Deadlines](agent-server-admission.md). |
| `:max_postponed_signals` | 1,000 | The queue limit. |
| `:max_directives_per_turn` | 1,000 | The Directive batch limit. |
| `:directive_timeout` | 5,000 ms | The bound on one Directive batch. |
| `:default_dispatch` | `nil` | The dispatch for an `Emit` with no target. |
| `:commit_timeout` | 5,000 ms | The bound on Plugin `after_commit/3` callbacks in one Turn. |
| `:readiness_timeout` | 5,000 ms | The bound on Plugin startup and composition changes. |
| `:persistence` | `false` | An instance Agent inherits the store unless you set `false`. Configure the store on the instance. |
| `:persistence_mode` | `:create` | `:create` or `:restore`. |
| `:persistence_timeout` | 5,000 ms | The bound on one durable save or restore. |
| `:idle_timeout` | `:infinity` | Standalone worker only. An instance uses `activation: [idle_residency_timeout: ms]` (default 300,000 ms). |
| `:idle_policy` | `:stop` | Standalone worker only. An instance selects `:hibernate` with persistence and `:stop` without it. |
| `:plugin_runtime_options` | `[]` | Runtime options per Plugin. See [Supervised Resources](../plugins/plugin-supervised-resources.livemd). |

The instance replaces both idle options in `:agent_server` and on each
`Jido.start_agent/3` call. To check the effective behavior, monitor the PID
before `Jido.AgentServer.await_ready/1` and compare the exit reason with
the table above. A per-Agent value can be accepted and have no effect.

## Next steps

- [Control Activations](inspect-and-control-activations.livemd) drains and reopens a running Agent.
- [Shutdown and Recovery](../operations/shutdown-and-recovery.md) applies this model to a deploy.
