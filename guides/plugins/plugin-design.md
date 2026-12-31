# Plugin Design

A Plugin adds one complete capability to an Agent through optional callbacks in one module. This guide tells what those callbacks can do and when each one runs. It also gives the rules that Jido checks when it loads a Plugin.

To make a Plugin step by step, use [Write a Stateful Plugin](write-a-stateful-plugin.livemd). To test a Plugin, use [Test Plugins](testing-plugins.livemd).

## When to write a Plugin

Use an Action or a Flow when the work belongs to one route. Use a Plugin when the capability must apply across routes or needs something a route handler cannot own:

- input derived for every Turn
- a private field in Agent state that handlers must not change
- a Directive type that only this capability understands
- a supervised process that lives as long as the Agent
- work that must run after a commit
- a stored form for its state that differs from the live form

## One module, selected callbacks

`use Jido.Plugin` and define only the callbacks you need. Jido selects capabilities from the defined callbacks at compile time. There are no roles and no separate modules to declare.

This Plugin counts completed Turns in a field that it owns:

```elixir
defmodule PluginDesign.TurnCounter do
  use Jido.Plugin

  @impl true
  def state_spec(_opts), do: {:turns, Jido.Joi.integer() |> Jido.Joi.default(0)}

  @impl true
  def reduce(reduction, _opts), do: {:ok, reduction.plugin_state + 1}
end

defmodule PluginDesign.Ticket do
  use Jido.Agent, name: "ticket", plugins: [PluginDesign.TurnCounter]

  state do
    schema Jido.Joi.object(%{open: Jido.Joi.boolean() |> Jido.Joi.default(true)})
  end

  routes do
    signal_source "/support/ticket"

    route "ticket.close", as: :close do
      action _input, schema: Jido.Joi.object(%{}), context: context do
        {:ok, %{context.agent_state | open: false}}
      end
    end
  end
end

ticket = PluginDesign.Ticket.instantiate!(id: "t-1")
%{open: true, turns: 0} = ticket.state

{:ok, closed, []} = PluginDesign.Ticket.cmd(ticket, PluginDesign.Ticket.close_signal!(%{}))
%{open: false, turns: 1} = closed.state
```

The handler returned the complete state, and it did not change `:turns`. After the handler succeeded, the Plugin updated its own field. [Write a Stateful Plugin](write-a-stateful-plugin.livemd) adds an owned field, options, and Turn input in steps.

## The callbacks

Each callback has one owner. The owner sets where the callback runs and what it can use.

| Owner | Callback | Purpose | Guide |
|---|---|---|---|
| Agent | `prepare/2` | Derive portable input for this Turn. | [Plugin Routing](plugin-input-and-routes.md) |
| Agent | `select_route/2` | Choose one route from the routes that match. | [Plugin Routing](plugin-input-and-routes.md) |
| Agent | `prepare_route_input/4` | Prepare parameters for the selected Action or Flow. | [Plugin Routing](plugin-input-and-routes.md) |
| Agent | `init_state/1` | Supply a missing owned field at instance creation. | [Plugin State](plugin-state-and-directives.md) |
| Agent | `state_spec/1` | Declare one owned state field and its schema. | [Write a Stateful Plugin](write-a-stateful-plugin.livemd) |
| Agent | `directives/1` | Declare owned Directive types. | [Custom Directives](plugin-custom-directives.livemd) |
| Agent | `reduce/2` | Calculate the next value of the owned field. | [Write a Stateful Plugin](write-a-stateful-plugin.livemd) |
| AgentServer | `validate_options/1` | Check AgentServer-owned options before startup. | [Supervised Resources](plugin-supervised-resources.livemd) |
| AgentServer | `admit/3` | Reject a Turn or derive transient input. | [Plugin Routing](plugin-input-and-routes.md) |
| AgentServer | `child_spec/1` | Start one supervised runtime process. | [Supervised Resources](plugin-supervised-resources.livemd) |
| AgentServer | `await_ready/2` | Report that the runtime can accept work. | [Supervised Resources](plugin-supervised-resources.livemd) |
| AgentServer | `before_commit/3` | Accept or reject the proposed owned value before commit. | — |
| AgentServer | `after_commit/3` | Observe each committed Turn. | [Test Plugins](testing-plugins.livemd) |
| AgentServer | `dispatch/4` | Run one owned Directive after commit. | [Custom Directives](plugin-custom-directives.livemd) |
| AgentServer | `prepare_outbound/4` | Change or reject an outbound Signal. | — |
| Persistence | `dump/3`, `load/3` | Convert the owned value for storage. | — |

Agent callbacks are pure. They run on the pure path, `Jido.Agent.cmd/3`, and on the live path through `Jido.AgentServer`. AgentServer callbacks run only on the live path. On the pure path, `context.plugin_inputs[plugin].runtime` is `nil`, and no post-commit callback runs. [Test Plugins](testing-plugins.livemd) tests the same Plugin on each path.

## When callbacks run in a Turn

On the live path, one Turn calls Plugin callbacks in this sequence:

1. `prepare/2` for each Plugin, in declaration order.
2. `admit/3` for each Plugin, in declaration order.
3. `select_route/2` on the one Plugin that defines it, if a Plugin defines it.
4. `prepare_route_input/4` for each Plugin, in declaration order. Jido then validates and runs the selected Action or Flow. If the handler changed a Plugin-owned field, Jido rejects the result.
5. Jido validates each Directive. Then it runs `reduce/2` for each Plugin, in declaration order.
6. `before_commit/3`, if a Plugin defines it. Only one Plugin in an activation can define it, and that Plugin must own a state field. If the callback returns `{:error, reason}`, the Turn fails before commit.
7. `dump/3`, if the server has persistence.
8. Commit. `Jido.AgentServer.call/3` returns `{:ok, %Jido.AgentServer.TurnResult{status: :committed}}`. If post-commit work is necessary, `effects` is `:pending`.
9. `after_commit/3` for each Plugin, in declaration order.
10. The Directives run in batch order. `dispatch/4` runs the owned Directives. For each outbound Signal, `prepare_outbound/4` runs in reverse declaration order.

A failure before commit fails the Turn, and the state does not change. If the server accepted the Turn, `call/3` returns `{:ok, turn_result}` with `status: :failed` and the reason in `error`. A failure after commit does not undo the commit. It stops the remaining hooks and Directives, and the server stays ready for the next Turn. To find when post-commit work stops and why, attach a handler to the `[:jido, :agent_server, :effects, :stop]` Telemetry event. [Test Plugins](testing-plugins.livemd) shows this method in its live tests.

## Declare a Plugin and its options

An Agent lists Plugins as a module or as `{module, map}`. The map needs atom keys and static data. Each module can appear once.

```elixir
defmodule PluginDesign.Labeler do
  use Jido.Plugin, option_keys: [agent: [:label], agent_server: [:strict]]

  alias Jido.Agent.Plugin.Preparation

  @impl true
  def prepare(%Preparation{}, opts), do: {:ok, %{label: opts[:label]}}

  @impl true
  def admit(_runtime, _admission, opts), do: {:ok, %{strict: opts[:strict]}}
end

defmodule PluginDesign.LabeledTicket do
  use Jido.Agent,
    name: "labeled_ticket",
    plugins: [{PluginDesign.Labeler, %{label: "billing", strict: true}}]

  state do
    schema Jido.Joi.object(%{label: Jido.Joi.string() |> Jido.Joi.default("")})
  end

  routes do
    signal_source "/support/labeled"

    route "ticket.label", as: :label do
      action _input, schema: Jido.Joi.object(%{}), context: context do
        prepared = context.plugin_inputs[PluginDesign.Labeler].prepared
        {:ok, %{context.agent_state | label: prepared.label}}
      end
    end
  end
end

labeled = PluginDesign.LabeledTicket.instantiate!(id: "t-2")
{:ok, %{state: %{label: "billing"}}, []} =
  PluginDesign.LabeledTicket.cmd(labeled, PluginDesign.LabeledTicket.label_signal!(%{}))
```

Callbacks get the options as a keyword list. Without `option_keys`, each callback gets all options. With `option_keys`, each owner gets only its listed keys. Thus, `prepare/2` above gets `:label`, and `admit/3` gets `:strict`. With `option_keys`, each declared option must have an owner, and each named owner must have one or more callbacks.

`plugin_runtime_options` in `Jido.start_agent/3` gives AgentServer-owned options for one server, for example a pid. [Test Plugins](testing-plugins.livemd) uses this method to give a test process to a Plugin.

`use Jido.Plugin` accepts these options:

| Option | Default | Meaning |
|---|---|---|
| `:id` | The module name as a string | Stable authoring name for the Plugin. |
| `:vsn` | `1` | Positive integer version. |
| `:option_keys` | `[]` | Maps `:agent`, `:agent_server`, and `:persistence` to their option keys. |
| `:sections` | `[]` | Spark DSL sections that the Plugin adds to the Agent DSL. |
| `:imports` | `[]` | Modules imported into those DSL sections. |

Any other key raises `ArgumentError` at compile time.

## Rules Jido checks

Jido validates a Plugin when it normalizes the declaration. Thus, a bad Plugin fails when you define the Agent or start the server, before a Turn runs.

```elixir
defmodule PluginDesign.ReducerWithoutState do
  use Jido.Plugin

  @impl true
  def reduce(reduction, _opts), do: {:ok, reduction.plugin_state}
end

invalid = PluginDesign.ReducerWithoutState

{:error, %{message: "Agent Plugin reduce/2 requires state_spec/1"}} =
  Jido.Agent.define(%{
    name: "invalid_plugin",
    plugins: [%{id: invalid.id(), provider: invalid, vsn: invalid.vsn(), data: %{}}]
  })
```

A data-defined Agent declares a Plugin in the map form above. If you use `use Jido.Agent` with the same Plugin, the compiler raises the same error. Because `Jido.Agent.define/1` returns the error, a test can examine these rules. [Test Plugins](testing-plugins.livemd) shows this test in "Test the contract".

| Rule | Reason |
|---|---|
| `init_state/1` and `reduce/2` require `state_spec/1`. | Both act on one owned field. |
| `dump/3` and `load/3` come as a pair and require `state_spec/1`. | Conversion applies only to an owned value. |
| `await_ready/2` requires `child_spec/1`. | A readiness check needs a runtime root. |
| `dispatch/4` requires `directives/1` with at least one type. | Dispatch handles only owned types. |
| An owned Directive needs `reduce/2` or `dispatch/4`. | Something must consume it. |
| Each owned Directive module defines a struct and `validate/1`. | Jido validates every Directive before commit. |
| A Directive type has one owner and cannot be a built-in type. | Dispatch must be unambiguous. |
| A state key is unique across Plugins and absent from the domain schema. | One field has one owner. |
| Only one Plugin can define `select_route/2`. | Route choice must have one authority. |
| Only one Plugin can define `before_commit/3`, and it must own a state field. The server does not start if this rule fails. | One field owner approves each commit. |

## Add Agent syntax

A Plugin can extend the Agent DSL with Spark sections. Three more callbacks turn that syntax into validated data: `lower/2` reads the DSL, `normalize/1` validates the result from any authoring path, and `verify/2` checks it against the complete Agent definition. The normalized data arrives in other callbacks as options.

```elixir
defmodule PluginDesign.Escalation do
  defstruct [:name, :after_turns, :__spark_metadata__]
end

defmodule PluginDesign.EscalationPolicy do
  @escalation %Spark.Dsl.Entity{
    name: :escalation,
    target: PluginDesign.Escalation,
    args: [:name],
    schema: [name: [type: :atom, required: true], after_turns: [type: :pos_integer, required: true]]
  }
  @section %Spark.Dsl.Section{
    name: :escalations,
    schema: [on: [type: :string, required: true]],
    entities: [@escalation]
  }

  use Jido.Plugin, id: "support.escalation_policy", sections: [@section]

  alias Spark.Dsl.Extension

  @impl true
  def lower(dsl, _config) do
    {:ok,
     %{
       on: Extension.get_opt(dsl, [:escalations], :on),
       levels: dsl |> Extension.get_entities([:escalations]) |> Enum.map(&Map.take(&1, [:name, :after_turns]))
     }}
  end

  @impl true
  def verify(data, definition) do
    if Enum.any?(definition.routes, &(&1.path == data.on)),
      do: :ok,
      else: {:error, :escalation_signal_needs_a_route}
  end

  @impl Jido.Plugin
  def state_spec(_opts), do: {:escalated, Jido.Joi.list(Jido.Joi.atom()) |> Jido.Joi.default([])}

  @impl Jido.Plugin
  def reduce(reduction, opts) do
    reached =
      for %{name: name, after_turns: after_turns} <- opts[:levels],
          reduction.candidate_state.replies >= after_turns,
          name not in reduction.plugin_state,
          do: name

    {:ok, reduction.plugin_state ++ reached}
  end
end

defmodule PluginDesign.EscalatingTicket do
  use Jido.Agent, name: "escalating_ticket", plugins: [PluginDesign.EscalationPolicy]

  state do
    schema Jido.Joi.object(%{replies: Jido.Joi.integer() |> Jido.Joi.default(0)})
  end

  escalations do
    on "ticket.reply"
    escalation :supervisor, after_turns: 1
    escalation :manager, after_turns: 2
  end

  routes do
    signal_source "/support/escalating"

    route "ticket.reply", as: :reply do
      action _input, schema: Jido.Joi.object(%{}), context: context do
        {:ok, %{context.agent_state | replies: context.agent_state.replies + 1}}
      end
    end
  end
end

escalating = PluginDesign.EscalatingTicket.instantiate!(id: "t-3")
reply = PluginDesign.EscalatingTicket.reply_signal!(%{})
{:ok, once, []} = PluginDesign.EscalatingTicket.cmd(escalating, reply)
[:supervisor] = once.state.escalated
{:ok, twice, []} = PluginDesign.EscalatingTicket.cmd(once, reply)
[:supervisor, :manager] = twice.state.escalated
```

A Plugin can also add routes through `derive_routes/1`. Refer to [Plugin Routing](plugin-input-and-routes.md).

## Next steps

- [Write a Stateful Plugin](write-a-stateful-plugin.livemd) makes a Plugin step by step.
- [Test Plugins](testing-plugins.livemd) tests a Plugin on the callback, pure, and live paths.
- [Plugin Routing](plugin-input-and-routes.md) shows Turn input and route selection.
- [Supervised Resources](plugin-supervised-resources.livemd) shows a Plugin runtime process.
