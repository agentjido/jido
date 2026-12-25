# Upgrade a Running Agent

Use `Jido.upgrade_agent/4` to change the saved definition or state of one
durable Agent at its stable `Jido.Agent.Address`. Use `Jido.replace_agent/4`
to replace the definition of an inactive Agent with a complete new one. These
are administrative operations. A normal Agent command can change state and
return runtime Directives, but it cannot change routes, Plugins, or topology.

Both functions need a Jido instance with a stable `:namespace` and a
persistence profile.

```elixir
defmodule UpgradeGuide.Increment do
  use Jido.Action, name: "upgrade_guide_increment"

  @impl Jido.Action
  def run(_input, %{agent_state: state}), do: {:ok, %{state | count: state.count + 1}}
end

defmodule UpgradeGuide.Counter do
  use Jido.Agent, name: "upgrade_guide_counter", vsn: 1

  state do
    schema Jido.Joi.object(%{count: Jido.Joi.integer() |> Jido.Joi.default(0)})
  end

  routes do
    signal_source "/guides/upgrade"
    route "counter.increment", UpgradeGuide.Increment, as: :increment
  end
end

{:ok, _ets} = Supervisor.start_link([Jido.Persistence.ETS], strategy: :one_for_one)

{:ok, _} =
  Jido.start_link(
    name: UpgradeGuide.Jido,
    namespace: "guides/upgrade",
    persistence: {Jido.Persistence.ETS, table: :upgrade_guide}
  )

{:ok, address} = Jido.agent_address(UpgradeGuide.Jido, "counter-1")
counter = UpgradeGuide.Counter.instantiate!(id: address.id, state: %{count: 2})
{:ok, ^address} = Jido.create_agent(UpgradeGuide.Jido, address, counter)
{:ok, first} = Jido.activate_agent(UpgradeGuide.Jido, address)
```

## Write the upgrade Action

An upgrade Action receives `%{snapshot: snapshot}` with the saved Agent. It
must return `{:ok, %{snapshot: next}}` with the complete next snapshot. It must
keep the Agent ID and origin module, and it must not return Directives. A new
definition must have a greater `vsn`. See
[Checkpoints and Upgrades](../durability/checkpoints-and-data-upgrades.md#write-an-upgrade-action)
for the complete contract.

```elixir
defmodule UpgradeGuide.AdvanceVersion do
  use Jido.Action, name: "upgrade_guide_advance_version"

  @impl Jido.Action
  def run(%{snapshot: %{agent: saved}}, _context) do
    with {:ok, next} <- Jido.Persistence.snapshot(%{saved | vsn: 2}),
         do: {:ok, %{snapshot: next}}
  end
end
```

## Upgrade the Agent

Pass the Address and the Action. Use `:context` to pass Action context.

```elixir
{:ok, ^address} = Jido.upgrade_agent(UpgradeGuide.Jido, address, UpgradeGuide.AdvanceVersion)

{:ok, replacement} = Jido.activate_agent(UpgradeGuide.Jido, address)
true = replacement != first

%{agent: %{vsn: 2, state: %{count: 2}}} = Jido.AgentServer.snapshot(replacement)

{:ok, %Jido.AgentServer.TurnResult{status: :committed}} =
  Jido.call(UpgradeGuide.Jido, address, UpgradeGuide.Counter.increment_signal!(%{}))

%{count: 3} = Jido.AgentServer.snapshot(replacement).agent.state
```

## Runtime rules

- A resident activation must be idle, with an empty queue and no pending
  effects. Jido stops it before it writes the upgrade, and it activates the
  Agent again afterward.
- Busy work returns `{:error, :agent_busy}`. The request does not wait in the
  command queue.
- A record with a nonterminal durable Turn returns `{:error, :turn_in_flight}`.
- Jido validates the complete definition and state before it writes them, and
  it writes the next revision with compare-and-swap.
- If the upgrade fails after Jido stopped the activation, the Agent stays
  inactive. Activate it again with `Jido.activate_agent/3`.
- The activation restarts under the same stable `Jido.Agent.Address`.
- The AgentServer PID changes.
- Jido does not migrate an active durable Flow.

Use the stable Address for later calls. Do not retain the old PID as the Agent
identity.

## Replace an inactive definition

`Jido.replace_agent/4` writes a new definition for an Agent that is not
resident. Pass the saved definition as `expected:`, so a concurrent change
fails instead of being overwritten. `state_policy: :preserve`, the default,
keeps the saved state. `state_policy: :reset` uses the initial state of the
replacement.

```elixir
defmodule UpgradeGuide.CounterV3 do
  use Jido.Agent, name: "upgrade_guide_counter", vsn: 3

  state do
    schema Jido.Joi.object(%{
             count: Jido.Joi.integer() |> Jido.Joi.default(0),
             label: Jido.Joi.string() |> Jido.Joi.default("main")
           })
  end

  routes do
    signal_source "/guides/upgrade"
    route "counter.increment", UpgradeGuide.Increment, as: :increment
  end
end

:ok = Jido.stop_agent(UpgradeGuide.Jido, replacement)

{:ok, saved} = Jido.Persistence.load_agent(UpgradeGuide.Jido, UpgradeGuide.Counter, address.id)

{:ok, ^address} =
  Jido.replace_agent(UpgradeGuide.Jido, address, UpgradeGuide.CounterV3,
    expected: Jido.Agent.definition(saved),
    state_policy: :reset
  )

{:ok, replaced} = Jido.activate_agent(UpgradeGuide.Jido, address)
%{vsn: 3, state: %{count: 0, label: "main"}} = Jido.AgentServer.snapshot(replaced).agent
```

A resident Agent returns `{:error, :agent_running}`. A retained Turn result
returns `{:error, :result_acknowledgement_required}`.

## Example

The runnable
[Whole Definition Upgrade](https://github.com/agentjido/jido/blob/main/examples/06_agent_server/06_10_definition_changes/README.md)
lesson upgrades an activation and checks the stable Address and new PID in one
ExUnit test.
