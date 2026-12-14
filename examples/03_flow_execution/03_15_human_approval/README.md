# 03_15 Human Approval

A request waits for one approval, denial, or expiry event and then returns the
selected result.

## What you will learn

- How a Flow combines a submitted request with a bounded selection wait.
- How one addressed event resumes only the matching request.

## Read the code

In the [test](human_approval_test.exs), the [test host](../../../test/support/jido_exec/wait_host.ex)
starts the [Flow](human_approval.ex) for `request-1`. Follow the wait ID
into `host.accept/4`. The event includes the request ID and the reviewer.
Check the approved result and the submission effect for that same request.

## Run it

`mix test.examples examples/03_flow_execution/03_15_human_approval --warnings-as-errors`

Expected result: the matching approval event resumes the Flow and returns an
approved request with its submission effect.

## Important behavior

The request ID is part of the wait match. An unrelated approval cannot resume
the request. The timer gives the wait a finite expiry path.

## Limits

This test drives the approval branch with a local host and an explicit time.
It does not exercise denial, expiry or recovery after a crash. For public
hosting and a mismatched request ID, see [Durable Wait](../../13_durable_execution/13_06_durable_wait/README.md).

[Previous: Runic Runner](../03_14_runic_runner/README.md) |
[Next: Sequential Flow](../03_17_sequential_flow/README.md)
