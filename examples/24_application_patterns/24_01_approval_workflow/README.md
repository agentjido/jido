# 24_01 Approval Workflow

A multi-Turn flight Agent searches, selects, approves, and submits one
idempotent booking request. An approval counts only for the fare, search
revision and passenger that the reviewer saw. A held approval for `fare-1`
fails after the traveller selects `fare-2`, and `fare-2` stays pending.

## What you will learn

- How a Flow and separate commands form a multi-Turn application workflow.
- How an approval Signal carries the review a person saw, and how the Agent
  compares it with the current selection before it creates a Directive.
- How an approval Flow preserves a typed Directive in a plain effect list.
- How the Server commits state before Plugin dispatch.
- How correlated result Signals complete or fail the booking.

## Read the code

1. In the [first test](approval_workflow_test.exs), follow `search` and
   `select` through the [Agent](approval_workflow.ex) and
   [search Flow](search_flow.ex). Save the snapshot after selection.
2. `review(server)` calls `Review.from_state/1` in the [review](review.ex).
   It returns the search revision, fare ID, fare revision, price and passenger
   reference. The application shows this map to the reviewer and sends it
   back unchanged as the approval Signal data.
3. Follow `approve_signal(review)` to [`ApproveBooking`](booking_actions.ex).
   The Action builds the review again from current state and requires the two
   to be equal. The direct call then returns a candidate with status
   `:submitting` and a Directive. The booking service has received zero calls.
4. The hosted call commits the candidate. The [Plugin](booking_plugin.ex)
   dispatches the request. A later Turn changes the status to `:booked`.
   Check the single call and its idempotency key.
5. In the delayed approval test, the reviewer holds the review of `fare-1`
   while a second search and selection make `fare-2` current. The held
   approval fails in `same_review/2`. The snapshot does not change and the
   booking service has received zero calls. The next test returns the same
   fare ID at a new price, then makes each reviewed field stale by itself.
   The last test removes review fields.

Use the [ports](ports.ex) to replace the [local adapters](support/adapters.ex).
The [Livebook](approval_workflow.livemd) shows the same calls in a sequence diagram.

## Run it

```sh
mix test.examples examples/24_application_patterns/24_01_approval_workflow --warnings-as-errors
```

Expected result: a booking succeeds or fails in a later Turn and a stale
selection fails. An approval fails when it names an earlier fare, a fare whose
price or fare revision changed under the same ID, or an incomplete review. Each
of those leaves the selection pending and sends no booking request. Repeating
the approval Signal makes one provider call. Stale result Signals cannot
replace terminal state.

## Important behavior

Search and booking adapters are runtime clients in execution context. Portable
state and Directives contain no client PID. Named Actions represent first-class
business stages or stable Signal targets; they are not one-use helper wrappers.

An approval is a statement about one review. Keep this rule in an application
that copies the example: send what the reviewer saw with the decision, and
compare it with current state before any Directive is created. The route has
no other way to know which fare a person approved, because a later search or
selection replaces the earlier one in state. The idempotency key prevents a
second booking request. It cannot show that the reviewer saw the fare in that
request.

The approval route uses a one-step Flow. `ApproveBooking` returns its request
in a plain list, so direct Action and Flow execution preserve the same state
and Directive. A failed Flow or state validation does not dispatch the batch.

## Limits

The local adapters are deterministic learning fixtures. This example does not
provide durable delivery, provider retry, or recovery after process loss.

The comparison shows that an approval names the current selection. It does not
authenticate the reviewer or prove what a user interface displayed. `Review`
holds the fields this example treats as material. An application must add
every field that would change a reviewer's decision, such as the route or
fare rules. [Human review](../../16_guardrail_flows/16_03_human_review/README.md)
binds a durable Wait to a content digest in the same way.

Next: [Inbox](../24_02_inbox/README.md)
