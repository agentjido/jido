# Hibernate and Thaw

Hibernation saves an Agent, then stops its processes. Thawing starts a new process from that save. This guide shows how to use both to keep Agents out of memory between uses, and how to handle a save that fails.

The Agent needs a store and an instance with a namespace. The examples use `Jido.Persistence.ETS`, which keeps data in memory and suits development and tests. See [Make an Agent Durable](../durability/make-an-agent-durable.livemd) for stores and setup.

```elixir
{:ok, _ets_supervisor} = Supervisor.start_link([Jido.Persistence.ETS], strategy: :one_for_one)

defmodule HibernateGuide.Cart do
  use Jido.Agent, name: "cart"

  state do
    schema Jido.Joi.object(%{items: Jido.Joi.list(Jido.Joi.string()) |> Jido.Joi.default([])})
  end

  routes do
    signal_source "/carts"

    route "cart.add", as: :add do
      action %{sku: sku},
        schema: Jido.Joi.object(%{sku: Jido.Joi.string()}),
        context: context do
        {:ok, %{context.agent_state | items: context.agent_state.items ++ [sku]}}
      end
    end
  end
end

{:ok, _instance} =
  Jido.start(
    name: HibernateGuide.Jido,
    namespace: "guides/carts",
    persistence: {Jido.Persistence.ETS, table: :hibernate_guide}
  )
```

## Save a change

An Agent inherits the persistence profile of its instance. A committed
Turn saves its state. The instance can stop an idle worker and keep the
record. This operation is called hibernation or passivation.

```elixir
{:ok, cart} = Jido.start_agent(HibernateGuide.Jido, HibernateGuide.Cart, id: "cart-1")
:ok = Jido.AgentServer.await_ready(cart)

{:ok, %{status: :committed, agent_revision: 1}} =
  Jido.AgentServer.call(cart, HibernateGuide.Cart.add_signal!(%{sku: "tea"}))

:ok = Jido.stop_agent(HibernateGuide.Jido, cart)
```

Here we stop the worker explicitly after the save. The record still
exists. A stop does not create a new checkpoint or delete the record.

## Thaw an Agent

Use `Jido.thaw/4` to restore an existing record. Wait for readiness before
you read the snapshot. In a partition, pass the same `:partition` at startup
and restore.

```elixir
{:ok, thawed} = Jido.thaw(HibernateGuide.Jido, HibernateGuide.Cart, "cart-1")
:ok = Jido.AgentServer.await_ready(thawed)

%{agent: %{state: %{items: ["tea"]}}, agent_revision: 1} = Jido.AgentServer.snapshot(thawed)
```

The revision continues from the save. For a definition change, see
[Upgrade Live Agents](upgrade-live-agents.md).

## Activate on demand

Use an Address when a caller does not know if the Agent is resident.
`Jido.create_agent/4` creates a durable record and rejects a duplicate.
`Jido.activate_agent/3` restores an existing record or returns the current
worker. `Jido.call/4` can activate the Agent and deliver a Signal in one call.

```elixir
:ok = Jido.stop_agent(HibernateGuide.Jido, thawed)
{:ok, address} = Jido.agent_address(HibernateGuide.Jido, "cart-1")
{:ok, activated} = Jido.activate_agent(HibernateGuide.Jido, address)
:ok = Jido.AgentServer.await_ready(activated)
{:ok, ^activated} = Jido.activate_agent(HibernateGuide.Jido, address)

{:ok, %{status: :committed}} =
  Jido.call(HibernateGuide.Jido, address, HibernateGuide.Cart.add_signal!(%{sku: "scone"}))

%{agent: %{state: %{items: ["tea", "scone"]}}} = Jido.AgentServer.snapshot(activated)
```

## Hibernate when idle

Set `activation: [idle_residency_timeout: milliseconds]` on the **instance**.
The default is five minutes. The instance replaces the worker options
`:idle_timeout` and `:idle_policy`, even if you pass them to
`Jido.start_agent/3`. A successful start does not confirm that a per-Agent
timeout took effect.

Use a separate instance for this short demonstration. Monitor the worker,
wait for readiness and check the exit reason. The monitor observes one PID.
The Address identifies the saved Agent across activations.

```elixir
{:ok, _idle_instance} =
  Jido.start(
    name: HibernateGuide.ShortStay,
    namespace: "guides/short-stay",
    persistence: {Jido.Persistence.ETS, table: :short_stay_carts},
    activation: [idle_residency_timeout: 50]
  )

{:ok, idle_cart} =
  Jido.start_agent(HibernateGuide.ShortStay, HibernateGuide.Cart,
    id: "cart-3",
    state: %{items: ["tea"]}
  )

monitor = Process.monitor(idle_cart)
:ok = Jido.AgentServer.await_ready(idle_cart)

receive do
  {:DOWN, ^monitor, :process, ^idle_cart, {:shutdown, :hibernate}} -> :saved_and_stopped
after
  2_000 -> raise "the Agent did not hibernate"
end
```

If the PID stays alive, check the instance activation settings and the
worker's admission and work state. The timer requires open admission and
a safe point for passivation. A durable Flow can also passivate while
waiting for input. See [Durable Turns and Flows](../durability/durable-turns-and-flows.livemd).

| Configuration | Idle behavior |
| --- | --- |
| Instance with persistence and an Agent that inherits it | Save and exit with `{:shutdown, :hibernate}`. |
| Instance without persistence or Agent with `persistence: false` | Stop with `{:shutdown, :idle_timeout}`. No record is saved. |
| Standalone activation without `:jido` | Use the worker's `:idle_timeout` and `:idle_policy`. The defaults are `:infinity` and `:stop`. Hibernation requires persistence. |

See [Control Activations](inspect-and-control-activations.livemd) for
admission and the nonpersistent case.

## Handle a failed hibernation

After an automatic save failure, inspect `Jido.AgentServer.status/2`.
A known rejection can leave the live Agent quiesced. Correct the store
problem before you call `Jido.AgentServer.resume/2`. An uncertain write
requires reconciliation.

`:blocked` protects you from a split outcome. After an uncertain save, the
store may hold a newer value than the live Agent, or the same value. New Turns
get `:quiesced`, `Jido.AgentServer.resume/2` and a direct stop return
`{:error, :unsafe_resume}`, and a worker restart keeps the block. Reads still
work. Resolve the stable Address, call `Jido.reconcile_agent/3`, verify the
replacement activation, and then stop it if cleanup is required.
Reconciliation terminates the faulted activation and restores a replacement
from the authoritative record.

A save that is part of a Turn follows a separate rule: a conflict or an uncertain result faults the activation, and any other failure stops it. See [Revisions and Conflicts](../durability/durable-revisions-and-conflicts.md).

## Related

- [Durable Agent Activation](../durability/durable-agent-activation.livemd) follows activation across restarts.
- [Deletion and Tombstones](../durability/deletion-and-tombstones.md) removes a saved Agent with `Jido.delete_agent/3`.
