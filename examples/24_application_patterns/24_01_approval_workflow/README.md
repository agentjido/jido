# 24_01 Approval Workflow

A multi-Turn flight Agent searches, selects, approves, and submits one
idempotent booking request.

## What you will learn

- How a Flow and separate commands form a multi-Turn application workflow.
- How an approval Flow preserves a typed Directive in a plain effect list.
- How the Server commits state before Plugin dispatch.
- How correlated result Signals complete or fail the booking.

## Read the code

1. In the [first test](approval_workflow_test.exs), follow `search` and
   `select` through the [Agent](approval_workflow.ex) and
   [search Flow](search_flow.ex). Save the snapshot after selection.
2. Follow `approve_signal()` to [`ApproveBooking`](booking_actions.ex).
   The direct call returns a candidate with status `:submitting` and a
   Directive. The booking service has received zero calls.
3. The hosted call commits the candidate. The [Plugin](booking_plugin.ex)
   dispatches the request. A later Turn changes the status to `:booked`.
   Check the single call and its idempotency key.

Use the [ports](ports.ex) to replace the [local adapters](support/adapters.ex).
The [Livebook](approval_workflow.livemd) shows the same calls in a sequence diagram.

## Run it

```sh
mix test.examples examples/24_application_patterns/24_01_approval_workflow --warnings-as-errors
```

Expected result: a booking succeeds or fails in a later Turn, stale selection
fails, duplicate approval makes one provider call, and stale result Signals
cannot replace terminal state.

## Important behavior

Search and booking adapters are runtime clients in execution context. Portable
state and Directives contain no client PID. Named Actions represent first-class
business stages or stable Signal targets; they are not one-use helper wrappers.

The approval route uses a one-step Flow. `ApproveBooking` returns its request
in a plain list, so direct Action and Flow execution preserve the same state
and Directive. A failed Flow or state validation does not dispatch the batch.

## Limits

The local adapters are deterministic learning fixtures. This example does not
provide durable delivery, provider retry, or recovery after process loss.

Next: [Inbox](../24_02_inbox/README.md)
