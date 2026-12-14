# 04_08 Data-defined Agent

Import an Agent from JSON with a state Plugin and the core Timer Plugin.

## What you will learn

- How trusted Catalog entries resolve data-defined Actions and Plugins.
- How one JSON definition starts the same Agent behavior as a code definition.
- Where definition data ends and instance identity, state, and persistence begin.

## Read the code

1. In the [first test](data_defined_agent_test.exs), follow the definition
   through [`encode/0`](data_defined_agent.ex) and back through the decoder.
   A direct call and a hosted call both produce count 3 after one Turn.
2. The Timer test starts with a [saved document](fixtures/agent.json).
   `registry/0` supplies the installed targets that the decoder can use.
   Compare the empty definition fields with the Agent after startup.
3. The first Turn schedules work. The next Turn updates the count.
   See the [Timer import tests](../../../test/jido/agent/timer_codec_test.exs)
   for additional validation cases.

## Run it

```sh
mix test.examples examples/04_agents/04_08_data_defined_agent --warnings-as-errors
```

## Important behavior

The definitions survive a JSON round trip. A missing Timer reference
or empty Registry prevents import.

## Limits

A definition contains neither instance ID nor state. The caller supplies
them at instantiation. JSON import needs the installed Action and Plugin
code. A one-shot timer can be lost on restart.

For a composed Agent, see [Named Agents](../../10_declared_agent_topologies/10_01_named_agents/README.md).
See [Plugin DSL](../../05_plugins/05_07_plugin_dsl/README.md) for custom syntax
that produces the same contribution format.

[Previous: Agent Views](../04_07_agent_views/README.md) |
[Next: Plugins](../../05_plugins/README.md)
