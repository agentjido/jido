# 12_04 Plugin State Conversion

A Plugin converts only its owned state field to and from a portable stored form.

## What you will learn

- How `dump/3` and `load/3` convert Plugin-owned state.
- How malformed or missing stored Plugin state blocks Agent startup.

## Read the code

Start with `visible: 3` and `owned: 7` in the [test](persisted_state_test.exs).
Follow the [Agent](persisted_state.ex) through the [Plugin
callbacks](persisted_state_plugin.ex). Compare the stored form of the owned
field with the complete Agent after loading.

## Run it

`mix test.examples examples/12_persistence/12_04_plugin_state_conversion --warnings-as-errors`

Expected result: the Plugin-owned integer is stored as a string and restores as an integer. An invalid stored value does not start an Agent.

## Important behavior

Each callback receives only its paired Plugin value. It cannot change the complete Agent state, record revision, or adapter.

## Limits

The example uses a small string format. It does not define a schema migration policy.

Previous: [Portable Checkpoint](../12_03_portable_checkpoint/README.md) | Next: [Durable Delete](../12_05_durable_delete/README.md)
