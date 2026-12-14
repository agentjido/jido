# 00_06 Runtime inspection

Wait for an expense decision, commit the result, run a notification effect,
and inspect one later failure.

## What you will learn

- How `TurnResult`, `Status`, and `Snapshot` show different runtime facts.
- How an Agent wait resumes from a normal Signal.
- How a Plugin effect runs after commit and stops with its Agent.

## Read the code

1. The [test](runtime_inspection_test.exs) starts a named instance with
   ETS storage, then calls `review_signal/1`. This lesson starts at the
   review step. It does not run the previous lesson's amount check.
2. In [ObservedExpense.Approval](runtime_inspection.ex), `decision` waits
   for an approval or rejection with the same report ID, or a timer.
   Compare the Turn IDs before and after the test sends `decision_signal/2`.
3. The `finish` step returns the approved state and an `ExpenseNotification`.
   Follow [dispatch/4](notification.ex) to the notification runtime.
   It reads a snapshot when it records the effect. The test checks that
   this snapshot already contains the approval at revision 1.
4. The test sends invalid data. The approved state survives. The cleanup
   test monitors the runtime and checks that it stops with the Agent.

## Run it

```sh
mix test.examples examples/00_start_here/00_06_runtime_inspection --warnings-as-errors
```

Expected result: the Agent waits, approves the expense, records one
post-commit notification, preserves the approved state after a failed Turn,
and cleans up its notification runtime.

## Limits

The ETS record can restore an Agent process in the same BEAM. It does not
survive BEAM loss. The notification has no retry or idempotency contract.

## Core Fit and Gaps

The wait requires a persistent instance with a stable namespace. Set
`persistence: :inherit` on the Agent. See [where waits can run](../../../guides/flow-runtime/flow-waits.md#know-where-waits-can-run)
for the setup and [EX-001](../../core_gaps.md#ex-001-a-first-hour-wait-requires-persistence-setup-resolved)
for the failure that led to this rule.

Previous: [Hosted Agent](../00_05_hosted_agent/README.md)
