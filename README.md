# Jido

[![Hex.pm](https://img.shields.io/hexpm/v/jido.svg)](https://hex.pm/packages/jido)
[![Hex Docs](https://img.shields.io/badge/hex-docs-lightgreen.svg)](https://hexdocs.pm/jido/3.0.0-beta.3/)
[![CI](https://github.com/agentjido/jido/actions/workflows/ci.yml/badge.svg)](https://github.com/agentjido/jido/actions/workflows/ci.yml)
[![License](https://img.shields.io/hexpm/l/jido.svg)](https://github.com/agentjido/jido/blob/main/LICENSE)
[![Ecosystem](https://img.shields.io/badge/ecosystem-jido.run-0ea5e9.svg)](https://jido.run/ecosystem)
[![Discord](https://img.shields.io/badge/discord-join-5865F2.svg?logo=discord&logoColor=white)](https://jido.run/discord)

Jido is a durable actor and agent framework for Elixir teams building stateful
agents, workflows, and multi-agent systems on OTP. Hand-written GenServers make
agent state, input validation, and recovery hard to test and keep consistent.
Jido gives you declarative Agents whose state changes only through validated
Actions, which you can test as plain values and run under supervision.

Jido is the core package: version 3.0 includes the Actions, Signals, and AI
reasoning that Jido 2.x shipped as `jido_action`, `jido_signal`, and `jido_ai`,
so you need no other Jido package to start.

[Documentation](https://hexdocs.pm/jido/3.0.0-beta.3/) · [Jido ecosystem](https://jido.run/ecosystem)

> **Status:** This README documents 3.0.0-beta.3, a prerelease for evaluation.
> APIs can change between betas. For production, use the stable
> [2.4.1 release](https://hexdocs.pm/jido/2.4.1/). To move from 2.x, follow the
> [v2-to-v3 migration guide](https://github.com/agentjido/jido/blob/v3.0.0-beta.3/guides/reference/v2-to-v3-migration.md).

## Why Jido?

An agent written as a plain GenServer mixes state, message handling, and side
effects in one process. Each one needs its own input checks, its own answer to
what state survives a crash halfway through a handler, its own persistence
code, and tests that start processes. Jido splits that work: you write Actions
and Agents as validated data and functions, and an AgentServer runs one turn
at a time, validates and commits the next state, and only then performs the
effects the turn requested. Each outcome links to code that shows it:

- **Testable turns.** `cmd/3` runs a turn without a process, and schemas reject
  bad input first. See [Test a turn without a process](#test-a-turn-without-a-process).
- **Composable work.** A Flow connects Actions by data, and Jido derives the
  order. See [Compose Actions into a Flow](#compose-actions-into-a-flow).
- **Recovery.** Durable Agents restore committed state from File, Mnesia, Ecto,
  Redis, S3, or Bedrock stores. See [Recover committed state](#recover-committed-state).
- **Effects after commit.** Directives run only once the turn commits. See
  [Jido Mental Model](https://hexdocs.pm/jido/3.0.0-beta.3/jido-mental-model.html).
- **Bounded AI.** A ReAct Agent calls tools within model-call and tool-round
  limits. See [Build a bounded AI reasoning Agent](#build-a-bounded-ai-reasoning-agent).
- **Reusable capabilities.** A Plugin adds state and behavior across routes.
  See [Extend an Agent with a Plugin](#extend-an-agent-with-a-plugin).

## Installation

Jido requires Elixir 1.18 or later. Add the beta to `deps/0` in `mix.exs`.
Prereleases are pinned exactly:

```elixir
def deps do
  [
    {:jido, "== 3.0.0-beta.3"}
  ]
end
```

Run `mix deps.get`. Jido starts its own OTP application, so no other setup is
needed.

## Quick start

This example defines an Action and an Agent, starts a Jido instance, sends two
Signals, and prints the committed state. It runs locally with no external
service or API key. Save it as `quickstart.exs` in your project and run
`mix run quickstart.exs`.

```elixir
defmodule Counter.Increment do
  use Jido.Action,
    name: "counter_increment",
    schema: Jido.Joi.object(%{by: Jido.Joi.integer() |> Jido.Joi.min(1)})

  @impl true
  def run(%{by: by}, %{agent_state: state}) do
    {:ok, %{state | count: state.count + by}}
  end
end

defmodule Counter.Agent do
  use Jido.Agent, name: "counter"

  state do
    schema Jido.Joi.object(%{count: Jido.Joi.integer() |> Jido.Joi.default(0)})
  end

  routes do
    signal_source "/counter"
    route "counter.increment", Counter.Increment, as: :increment
  end
end

{:ok, _instance} = Jido.start(name: Counter.Jido)
{:ok, server} = Jido.start_agent(Counter.Jido, Counter.Agent, id: "counter-1")
:ok = Jido.AgentServer.await_ready(server)

increment = Counter.Agent.increment_signal!(%{by: 2})
{:ok, %{status: :committed}} = Jido.AgentServer.call(server, increment)
{:ok, %{status: :committed}} = Jido.AgentServer.call(server, increment)

IO.inspect(Jido.AgentServer.snapshot(server).agent.state)
#=> %{count: 4}
```

The Agent server kept its state between the two calls. The route's
`as: :increment` option generated `increment_signal!/1`. In an application, add
the Jido instance to your supervision tree instead of calling `Jido.start/1`.

## How it works

Jido keeps Agent behavior in validated data and functions, and runs that
behavior in OTP processes only when you need it live. A live turn takes this
path:

```text
Signal
  -> AgentServer queue
  -> first matching route on the Agent
  -> Action or Flow, with the Agent state in its context
  -> next state and Directives
  -> validate the next state against the schema
  -> commit
  -> perform the Directives
```

The pieces:

- **Signal**: an event envelope with a `type`, a `source`, and `data`. Routes
  match on `type`.
- **Agent**: a definition with a state schema, routes, and Plugins. An Agent
  instance adds an `id` and complete `state`, and it is an immutable value.
- **Action**: one named unit of work with validated input. It returns the next
  state, and optionally Directives.
- **Flow**: a named graph of Action calls. Each step names the data it reads,
  and those data dependencies set the execution order.
- **Directive**: a request for an effect, such as a reply, returned as data.
  The runtime performs it.
- **AgentServer**: the process that owns one Agent's committed state and runs
  its turns one at a time. A Jido instance supervises AgentServers and their
  registry.

A failed turn changes no Agent data: on an error, the committed state stays as
it was and the server keeps running. That guarantee covers state, not the
outside world. An Action runs ordinary code, so a database write or HTTP call
it makes stays done even if the turn later fails. When an effect must happen
only after a commit, return a Directive instead and let the server perform it.

Your application owns the Actions, Agents, and the Jido instance in its
supervision tree. Jido owns queueing, validation, commit, Directive delivery,
persistence, and process lifecycle. The
[Jido Mental Model](https://hexdocs.pm/jido/3.0.0-beta.3/jido-mental-model.html)
runs this path in code.

## Examples

Each example is complete and runs against 3.0.0-beta.3 with no API key unless
it says otherwise. Run the scripts from your project with `mix run <file>`.

### Test a turn without a process

`cmd/3` runs one turn on an Agent value and returns the next value and its
Directives. No process starts, so tests can run `async: true`. Move the two
modules from the [Quick start](#quick-start) into `lib/counter.ex`, save this
as `test/counter_test.exs`, and run `mix test test/counter_test.exs`.

```elixir
defmodule CounterTest do
  use ExUnit.Case, async: true

  test "a turn returns a new Agent value" do
    counter = Counter.Agent.instantiate!(id: "counter-test")
    signal = Counter.Agent.increment_signal!(%{by: 3})

    assert {:ok, next, []} = Counter.Agent.cmd(counter, signal)
    assert counter.state.count == 0
    assert next.state.count == 3
  end

  test "invalid input is rejected before the Action runs" do
    counter = Counter.Agent.instantiate!(id: "counter-test")
    signal = Counter.Agent.increment_signal!(%{by: 0})

    assert {:error, %Jido.Error.ValidationError{message: message}} =
             Counter.Agent.cmd(counter, signal)

    assert message == "too small: must be at least 1, at by"
  end
end
```

Both tests pass. The original value still has `count: 0`, the new value has
`count: 3`, and the empty list means the turn requested no Directives.
[Test Jido Code](https://hexdocs.pm/jido/3.0.0-beta.3/testing-jido-code.html)
covers pure and live tests.

### Compose Actions into a Flow

A Flow connects Actions by the data each step reads. Here `"tax"` reads the
`"sum"` step's result, so it runs second even though it is written first. The
script needs no Agent or process. Save it as `flow.exs`.

```elixir
defmodule Invoice.SumLines do
  use Jido.Action,
    name: "invoice_sum_lines",
    schema: Jido.Joi.object(%{lines: Jido.Joi.list(Jido.Joi.integer())})

  @impl true
  def run(%{lines: lines}, _context), do: {:ok, %{subtotal_cents: Enum.sum(lines)}}
end

defmodule Invoice.AddTax do
  use Jido.Action,
    name: "invoice_add_tax",
    schema:
      Jido.Joi.object(%{subtotal_cents: Jido.Joi.integer(), tax_percent: Jido.Joi.integer()})

  @impl true
  def run(%{subtotal_cents: subtotal, tax_percent: tax_percent}, _context) do
    {:ok, %{total_cents: subtotal + div(subtotal * tax_percent, 100)}}
  end
end

defmodule Invoice.Price do
  use Jido.Flow,
    name: "invoice_price",
    schema: Jido.Joi.object(%{lines: Jido.Joi.list(Jido.Joi.integer())})

  flow do
    step "tax",
      action: Invoice.AddTax,
      params: %{subtotal_cents: result("sum", :subtotal_cents), tax_percent: context(:tax_percent)}

    step "sum", action: Invoice.SumLines, params: %{lines: input(:lines)}

    output result("tax")
  end
end

IO.inspect(Jido.Exec.run(Invoice.Price, %{lines: [1_200, 300]}, %{tax_percent: 10}))
#=> {:ok, %{total_cents: 1650}}
```

`input/1` reads the Flow's input, `context/1` reads the run context, and
`result/2` reads another step. The compiler rejects a reference to an unknown
step, a cycle, or a missing `output`. An Agent route can target a Flow the same
way it targets an Action.
[Build Your First Flow](https://hexdocs.pm/jido/3.0.0-beta.3/build-your-first-flow.html)
adds choices, inline steps, and error handling.

### Recover committed state

A durable Agent saves each committed turn to a store and restores from it. It
needs an instance with a stable `namespace` and a persistent adapter. The
Quick start instance has neither, so its state lives only in memory. The ETS
adapter is fine for tests but does not survive a BEAM restart.

This script uses `Jido.Persistence.File`. It writes Agent records to a new
directory under `System.tmp_dir!()` and leaves them there; delete the printed
directory when you are done. Save it as `durable.exs`.

```elixir
defmodule Orders.AddItem do
  use Jido.Action, name: "orders_add_item", schema: Jido.Joi.object(%{sku: Jido.Joi.string()})

  @impl true
  def run(%{sku: sku}, %{agent_state: state}), do: {:ok, %{state | items: [sku | state.items]}}
end

defmodule Orders.Order do
  use Jido.Agent, name: "orders_order"

  state do
    schema Jido.Joi.object(%{items: Jido.Joi.list(Jido.Joi.string()) |> Jido.Joi.default([])})
  end

  routes do
    signal_source "/orders"
    route "order.add_item", Orders.AddItem, as: :add_item
  end
end

store = Path.join(System.tmp_dir!(), "jido-readme-#{System.os_time()}")
IO.puts("Agent records: #{store}")
opts = [name: Orders.Jido, namespace: "readme/orders", persistence: {Jido.Persistence.File, path: store}]

{:ok, _} = Jido.start(opts)
{:ok, address} = Jido.agent_address(Orders.Jido, "order-1001")
{:ok, ^address} = Jido.create_agent(Orders.Jido, address, Orders.Order)
{:ok, server} = Jido.activate_agent(Orders.Jido, address)
:ok = Jido.AgentServer.await_ready(server)

add = Orders.Order.add_item_signal!(%{sku: "sku-red-mug"})
{:ok, %{status: :committed}} = Jido.call(Orders.Jido, address, add)

# Stop every process, then start a new instance on the same namespace and store.
:ok = Jido.stop(Orders.Jido)
{:ok, _} = Jido.start(opts)
{:ok, restored} = Jido.activate_agent(Orders.Jido, address)
:ok = Jido.AgentServer.await_ready(restored)

IO.inspect(Jido.AgentServer.snapshot(restored).agent.state)
#=> %{items: ["sku-red-mug"]}
```

`create_agent/4` writes the initial record without starting a process, and
`activate_agent/3` restores an existing record into an AgentServer. The
restored state came from the files, not from memory. For production, pick an
adapter from the
[Persistence Matrix](https://hexdocs.pm/jido/3.0.0-beta.3/persistence-adapter-matrix.html):
the File adapter suits one node with a local disk, and the Ecto, Redis, S3,
and Bedrock adapters share records across nodes.
[Durable Agent Activation](https://hexdocs.pm/jido/3.0.0-beta.3/durable-agent-activation.html)
covers conflicts, deletion, and partitions.

### Build a bounded AI reasoning Agent

`use Jido.AI.Agent` defines a normal Agent with one route, `jido.ai.request`,
that targets a reasoning Flow. `Jido.AI.Reasoning.ReAct` is the model and tool
loop, and the `limits` block caps model calls and tool rounds per request. A
tool is an ordinary Action: its `name` and schema are what the model sees.

This first script calls no model and needs no key. It inspects the Agent and
validates a request before any model call. Save it as `ai.exs`.

```elixir
defmodule Billing.LookupInvoice do
  use Jido.Action,
    name: "lookup_invoice",
    description: "Look up the status of one invoice",
    schema: Jido.Joi.object(%{invoice_id: Jido.Joi.string()})

  @impl true
  def run(%{invoice_id: invoice_id}, _context) do
    {:ok, %{invoice_id: invoice_id, status: "paid"}}
  end
end

defmodule Billing.Agent do
  use Jido.AI.Agent, name: "billing_agent"

  ai do
    reasoning Jido.AI.Reasoning.ReAct do
      instructions "Answer billing questions. Use tools to check facts."

      limits do
        model_calls 4
        tool_rounds 2
      end
    end

    tools do
      action Billing.LookupInvoice
    end
  end
end

explained = Billing.Agent.explain()
IO.inspect({explained.tools, Map.take(explained.defaults.limits, [:model_calls, :tool_rounds])})
#=> {[Billing.LookupInvoice], %{model_calls: 4, tool_rounds: 2}}

{:ok, preflight} = Billing.Agent.preflight(%{input: "Is invoice INV-1042 paid?"})
IO.inspect(preflight.params.model)
#=> "openai:gpt-4o-mini"

{:error, error} = Billing.Agent.preflight(%{})
IO.inspect(Exception.message(error))
#=> "is required, at input"
```

`explain/0` reads the definition, and `preflight/1` validates one request and
compiles the Flow, so a bad request fails before it costs a model call. The
model is the ReAct default; set `model` in the `reasoning` block to change it.

The next block runs the loop against a real model. It needs `OPENAI_API_KEY`
in the environment, sends the prompt and tool results to OpenAI, and is billed
to that key. Append it to `ai.exs` and run `mix run ai.exs` again. Model output
varies, so no exact result is shown. Without a key, the match raises because
`cmd/3` returns `{:error, %Jido.Error.ExecutionError{}}` whose message names
the missing `:api_key`.

```elixir
agent = Billing.Agent.instantiate!(id: "billing-1")
request = Billing.Agent.request_signal!(%{input: "Is invoice INV-1042 paid?"})

{:ok, _agent, [%Jido.Agent.Directive.Reply{signal: reply}]} = Billing.Agent.cmd(agent, request)
IO.inspect(Map.take(reply.data, [:status, :output, :model_calls, :tool_calls]))
```

A completed run replies with `status: :completed`, the model's answer in
`:output`, and the model and tool call counts it used.
[Graph-First AI Agents](https://hexdocs.pm/jido/3.0.0-beta.3/graph-first-ai-agents.html)
runs the same loop offline with a scripted `Jido.AI.InferenceClient`, and
[Configure ReqLLM](https://hexdocs.pm/jido/3.0.0-beta.3/req-llm-configuration.html)
connects other providers.

### Extend an Agent with a Plugin

Use a route when work belongs to one Signal type. Use a Plugin when a
capability must apply across every route: a state field that handlers must not
change, input derived for every turn, a supervised process, or work after each
commit. This Plugin owns a `turns` field and counts completed turns. The script
runs pure turns only. Save it as `plugin.exs`.

```elixir
defmodule Support.TurnCounter do
  use Jido.Plugin

  @impl true
  def state_spec(_opts), do: {:turns, Jido.Joi.integer() |> Jido.Joi.default(0)}

  @impl true
  def reduce(reduction, _opts), do: {:ok, reduction.plugin_state + 1}
end

defmodule Support.Ticket do
  use Jido.Agent, name: "support_ticket", plugins: [Support.TurnCounter]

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

ticket = Support.Ticket.instantiate!(id: "ticket-1")
{:ok, closed, []} = Support.Ticket.cmd(ticket, Support.Ticket.close_signal!(%{}))
IO.inspect({ticket.state, closed.state})
#=> {%{open: true, turns: 0}, %{open: false, turns: 1}}
```

The route handler returned the state without touching `turns`, and the Plugin
updated its own field after the handler succeeded. A handler that changed
`turns` would fail the turn. Jido also ships Plugins such as
`Jido.Plugin.Timer`, which sends an Agent delayed and cron-scheduled Signals.
[Plugin Design](https://hexdocs.pm/jido/3.0.0-beta.3/plugin-design.html) lists
every callback, and [Timers](https://hexdocs.pm/jido/3.0.0-beta.3/timers.html)
covers the Timer Plugin.

## Running Jido in an application

In an application, define one instance module and start it in your supervision
tree after the services its Agents use, such as your Repo:

```elixir
defmodule MyApp.Jido do
  use Jido, otp_app: :my_app, namespace: "my-app/primary"
end

# In MyApp.Application.start/2
children = [MyApp.Jido]
```

Then pass `MyApp.Jido` wherever the examples pass `Counter.Jido` or
`Orders.Jido`. Keep these points in mind:

- **Naming.** The `namespace` is part of every durable record key, so keep it
  fixed once records exist. One namespace binds to one live instance per node.
- **Persistence.** Without `:persistence`, Agents live only in memory. Set one
  store per instance in `config/runtime.exs`. The snippet below writes records
  to `JIDO_STORE_PATH`, or to `priv/jido` when it is unset. Ecto needs
  `:ecto_sql` and a driver in your deps; the matrix covers the other adapters.
- **AI credentials.** Jido AI has no key setting of its own. ReqLLM reads
  provider keys such as `OPENAI_API_KEY` from the environment or from
  `config :req_llm`.

```elixir
import Config

config :my_app, MyApp.Jido,
  persistence: {Jido.Persistence.File, path: System.get_env("JIDO_STORE_PATH", "priv/jido")}

config :req_llm, openai_api_key: System.get_env("OPENAI_API_KEY")
```

[Production Setup](https://hexdocs.pm/jido/3.0.0-beta.3/production-configuration.html)
covers turn timeouts, queue limits, and logging, and
[Instances and Tenants](https://hexdocs.pm/jido/3.0.0-beta.3/configuration-and-tenant-isolation.html)
covers namespaces and partitions.

## When to use something else

- If you only need to call language models, without Agent state or
  supervision, use [ReqLLM](https://hex.pm/packages/req_llm) directly. Jido
  uses it for AI Agents.
- If one process with simple state is enough, a plain `GenServer` is less to
  learn. Choose Jido when you need validated state changes, durable recovery,
  or many cooperating Agents.

## Documentation

Start here:

- [Getting Started](https://hexdocs.pm/jido/3.0.0-beta.3/getting-started.html)
  goes from one Action to a running Agent, step by step.
- [Jido Mental Model](https://hexdocs.pm/jido/3.0.0-beta.3/jido-mental-model.html)
  explains how Actions, Agents, Signals, and Directives relate.
- [Build Your First Agent](https://hexdocs.pm/jido/3.0.0-beta.3/first-agent.html)
  covers Agent state, routes, and turns in detail.

Go further:

- [Flows](https://hexdocs.pm/jido/3.0.0-beta.3/flows.html) lists every Flow
  component and when to use it.
- [Graph-First AI Agents](https://hexdocs.pm/jido/3.0.0-beta.3/graph-first-ai-agents.html)
  builds and tests an AI Agent without a provider.
- [Persistence Matrix](https://hexdocs.pm/jido/3.0.0-beta.3/persistence-adapter-matrix.html)
  compares the seven built-in stores.

Reference:

- [Public API Guide](https://hexdocs.pm/jido/3.0.0-beta.3/public-api-reference.html)
  maps the supported public modules.
- [`Jido` module reference](https://hexdocs.pm/jido/3.0.0-beta.3/Jido.html)
  documents instances and the Agent lifecycle.
- [`Jido.Agent` module reference](https://hexdocs.pm/jido/3.0.0-beta.3/Jido.Agent.html)
  documents the Agent definition DSL and `cmd/3`.

## Versions and support

- **Release lines:** 3.0.0-beta.3 is the current prerelease
  (`{:jido, "== 3.0.0-beta.3"}`). 2.4.1 is the current stable release
  (`{:jido, "~> 2.4"}`).
- **Versioning:** a 3.0 beta can change APIs from the previous beta. The
  [changelog](https://github.com/agentjido/jido/blob/v3.0.0-beta.3/CHANGELOG.md)
  lists each beta's upgrade steps.
- **Elixir and OTP:** Jido requires Elixir `~> 1.18`. CI for 3.0.0-beta.3 runs
  on Elixir 1.18.4 with OTP 27.3.
- **Fixes:** 3.0 changes land on `main` and ship in the next prerelease;
  earlier prereleases are not patched. The 2.x line is maintained on the
  `v2.x` branch, gets security fixes in new patch releases, and stays
  supported after 3.0.0 ships, with no planned end date.
- **Security:** report vulnerabilities privately as described in the
  [security policy](https://github.com/agentjido/jido/blob/main/SECURITY.md),
  never in a public issue.

## Community and contributing

Ask questions and share what you build on [Discord](https://jido.run/discord).
Report bugs in [GitHub issues](https://github.com/agentjido/jido/issues). Read
[CONTRIBUTING.md](https://github.com/agentjido/jido/blob/main/CONTRIBUTING.md)
before opening a pull request: 3.0 work targets `main`, and 2.x maintenance
targets `v2.x`. It covers development setup and the required checks.

Run `mix test` and `mix test.examples` for quick local checks. Run
`mix test.slow` and `mix test.examples.slow` for the remaining cases.
Use `mix test test` and `mix test.examples.all` to run both complete sets.

## License

Jido is released under the
[Apache License 2.0](https://github.com/agentjido/jido/blob/main/LICENSE).
