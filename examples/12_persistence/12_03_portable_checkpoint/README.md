# 12_03 Portable Checkpoint

Persistence accepts portable domain data and rejects process-local BEAM values.

## What you will learn

- How default checkpoints validate the complete stored value.
- Why PIDs, ports, references, functions, improper lists, and bitstrings cannot be durable state.

## Read the code

The [test](checkpoint_portability_test.exs) inserts `self()` in the saved
worker field of the [payload Agent](checkpoint_portability_probe.ex). Follow
`Persistence.load_agent` to the error that identifies the invalid value.

## Run it

`mix test.examples examples/12_persistence/12_03_portable_checkpoint --warnings-as-errors`

Expected result: portable nested data saves and loads. A stored PID is rejected with its value path.

## Important behavior

Schema acceptance does not prove storage portability. Jido checks portability after custom conversion and before it accepts a record.

## Limits

This example does not test a VM restart. The core suite tests all prohibited term classes and cross-BEAM atom loading.

Previous: [Hibernate And Thaw](../12_02_hibernate_and_thaw/README.md) | Next: [Plugin State Conversion](../12_04_plugin_state_conversion/README.md)
