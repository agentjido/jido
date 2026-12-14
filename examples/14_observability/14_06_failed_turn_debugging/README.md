# 14_06 Failed Turn Debugging

A bad external Signal fails before commit, and public result, status, and
telemetry data agree on the outcome.

## What you will learn

- How generated Signal constructors build envelopes without running an Action
  input schema.
- How the hosted route validates that input before commit.
- How to compare `TurnResult`, `AgentServer.Status`, snapshot revision, and a
  settled telemetry event.

## Read the code

The [test](failed_turn_test.exs) sends −1 to the [Agent](failed_turn.ex).
Compare the failed Turn result with the settled event from
[EventProbe](../support/event_probe.ex). The Agent is idle again and its
revision stays at 0.

## Run it

`mix test.examples examples/14_observability/14_06_failed_turn_debugging --warnings-as-errors`

Expected result: the Turn returns `status: :failed`, revision stays zero, and
telemetry reports `committed?: false`.

## Important behavior

The generated helper validates the Signal contract, not the later Action input
contract. The detailed execution error belongs to the direct `TurnResult`.
Operational status keeps only a safe bounded outcome. Telemetry reports
classifying fields and does not copy the complete error or Agent state.

## Limits

This lesson covers route-input validation before commit. It does not cover a
crash during persistence or an effect failure after commit.

## Core Fit and Gaps

The three public surfaces give consistent failure evidence. The difference
between Signal construction and Action-input validation is a documentation
boundary that client authors must understand. A production incident timeline
still needs a host collector and retention policy.

Previous: [Runtime Timeline](../14_05_runtime_timeline/README.md) |
Next: [Safe Metadata](../14_07_safe_metadata/README.md)
