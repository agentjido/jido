# 13_11 Durable Signal Resume

A host calculates one schedule occurrence and sends its Signal to an open
durable wait.

## What you will learn

- How scheduled Signals resume saved Flow work.
- Why `Jido.Durable` does not own a timer process.

## Read the code

Start with the wait ID in the [test](signal_resume_test.exs). Follow the timer
occurrence that the host builds for the [Flow](signal_resume.ex). The test
checks generation 1 before calling `Durable.signal/5` and reading the daily
report.

## Run it

`mix test.examples examples/13_durable_execution/13_11_durable_signal_resume --warnings-as-errors`

Expected result: the occurrence Signal matches the saved wait and completes
the Flow.

## Important behavior

The example uses `Jido.Plugin.Timer.occurrence_signal/5`. AgentServer can
use the same Signal and delivery path.

## Limits

The durable facade stores work. The host still owns schedule calculation,
timer process lifecycle, and duplicate-delivery policy.

## Core Fit and Gaps

Timer Signal construction and durable wait delivery compose through public
contracts. No hidden timer runs inside `Jido.Durable`.

[Previous: Restart Recovery](../13_10_durable_flow_restart/README.md) |
[Next: Timed Resume](../13_12_durable_timed_resume/README.md)
