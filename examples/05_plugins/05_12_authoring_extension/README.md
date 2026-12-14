# 05_12 Authoring Plugin

One authoring-only Plugin adds a validated owner label to an Agent definition.

## What you will learn

- How a provider declares its own Spark DSL section.
- How `lower/2` converts that section into contribution data.
- How `normalize/1` validates both DSL and Map authoring data.
- How the provider ID and version identify the stored contribution.

## Read the code

Find `owner("examples")` in the [Agent](authoring_plugin.ex).
The `Labels` Plugin owns this section. Compare its entry with the
map supplied to `Agent.define/1` in the [test](authoring_plugin_test.exs).
Both definitions contain the same contribution. A command changes the
count to 3 and leaves the Plugin entries unchanged.

## Run it

```sh
mix test.examples examples/05_plugins/05_12_authoring_extension --warnings-as-errors
```

Expected result: DSL and Map authoring produce the same contribution. Invalid
labels and a version mismatch are rejected. A pure command updates the counter
and preserves the contribution.

## Important behavior

The Agent stores the provider data separately from core metadata and state:

```elixir
%{
  id: "examples.labels",
  provider: Jido.Examples.AuthoringPlugin.Labels,
  vsn: 1,
  data: %{owner: "examples"}
}
```

Lowering and validation must be deterministic. They must not start a process,
execute an Action, or contact an external service. This Plugin has no runtime
manifest. Pure Agent construction and command execution do not start an
AgentServer.

## Limits

This example teaches authoring-only Plugin data. It does not add runtime Plugin
behavior, topology endpoints, or a persistence upgrade Action. The provider
version identifies its contract; it does not perform an automatic upgrade.

An authoring-only Plugin needs no runtime adapter and can be part of an
AgentServer definition. Pure authoring does not start runtime work.

Previous: [Secure Signal](../05_11_secure_signal/README.md) |
Next: [AgentServer](../../06_agent_server/README.md)
