# 24_10 Generated Approval

Keep a workflow macro when you migrate from V2. The generated Agent saves
`release-v2` as the pending revision. Stop the Agent and restore it from ETS.
An approval and a rejection then compete for that revision. One commits.
The other fails without changing the decision.

## Run it

From the project root, run the offline test.

```sh
mix test.examples examples/24_application_patterns/24_10_generated_approval --warnings-as-errors
```

The test checks that the reviewer gets one notification, the pending state
survives a restart and the Agent finishes at revision two. Either decision
can win.

## Read the code

1. In [approval.ex](approval.ex), `Release` uses `Approval` to generate
   three Signal routes. The macro names its modules in full so an alias in
   the calling library cannot change a route.
2. The [test](approval_test.exs) calls `start_signal!/1`. The pure
   `Machine.start/2` returns the next state. The route adds a typed
   `Review` Directive. The server validates the struct before commit.
   The `Notify` Plugin dispatches a Signal after commit. The durable Turn
   uses a registered name because a PID cannot cross the storage boundary.
3. After restoration, `resume_signal!/1` and `timeout_signal!/1` both use
   `Machine.finish/3`. The first matching request clears the pending ID.
   The result map holds the business outcome. The third tuple element is
   reserved for Directives.
4. The test waits for both callers before it releases them. It checks
   the winning outcome, stale and duplicate decisions, and the final
   revision. It also checks a timeout and a malformed Directive.

## Limits

Use a new immutable ID for each revision and authenticate the reviewer
before you send a decision. The test uses a local mailbox. ETS survives a
worker restart in this instance. It does not provide disk storage or
guaranteed delivery. The host must arrange the timeout Signal.

For parallel work, give each branch explicit Flow inputs. Return branch
results under separate keys and join them before changing Agent state.
Keep durable progress and pending IDs in state. Pass permitted services
through explicit context. Do not depend on ambient process data. This
example does not port V2 forks, implicit context, legacy fan-out or mixed
Agent branches.

Previous: [Support Desk](../24_09_support_desk/README.md)

Next [Bounded Continuation](../24_11_bounded_continuation/README.md)
