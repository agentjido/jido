# 03_12 Wait and Signal

A test host holds a waiting workflow and resumes it with an approval Signal.

## What you will learn

- How Selection compiles to one Wait node.
- Why immediate `Jido.Exec.run/4` rejects a Flow that can wait.

## Read the code

Read [the waiting Flow](wait_and_signal.ex), then
[the test](wait_and_signal_test.exs).

The [test host](../../../test/support/jido_exec/wait_host.ex) supplies the
clock. Follow `host.accept` in the test. The approval carries the wait ID
and request ID. This test exercises the Signal path. For a saved timer,
see [Timed Resume](../../13_durable_execution/13_12_durable_timed_resume/README.md).

## Run it

`mix test.examples examples/03_flow_execution/03_12_wait_and_signal --warnings-as-errors`

The approval resumes the waiting workflow. The result names the selected
branch, `"approved"`, and includes the original Signal data.

## Important behavior

The test host is a deterministic local execution probe. Durable hosting is in
chapter 13.

## Limits

This lesson does not claim persistence across BEAM loss.

[Previous: Effects and Failure](../03_11_effects_and_failure/README.md) |
[Next: Compile to Runic](../03_13_compile_to_runic/README.md)
