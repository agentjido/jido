# 24_11 Bounded Continuation

Use a completed read after a stopped request. Keep the original outcome.

## Run it

```sh
mix test.examples examples/24_application_patterns/24_11_bounded_continuation --warnings-as-errors
```

The offline model first asks to read a private file. The Action refuses
that path. The model then requests this guide. The Action reads it once.
After two model calls, the Turn stops with `:blocked` and `:limits`.
The Thread and the application audit keep the reason and token usage.

## Read the code

Follow `start/3`, `continue/3` and `select_read/3` in the
[application](continuation.ex). The [test](continuation_test.exs) uses
[AIModel](../../../test/support/jido_examples/ai_model.ex) to inspect the
messages that reach each model call. It counts actual reads by Signal.
The operator test sets a stop flag after the read and before the final
answer. With no retries, the output guard blocks the reply. The recorded
reason is `Operator stopped the request.` The application never marks
the stopped request as successful.

## Decide whether to continue

1. Store the returned application state. It owns one Session, the audit
   and a finite count of model calls. Each Turn can use only the calls
   that remain. A continuation can use one call and no tools.
2. Stop on cancellation, denial or an empty budget. Check the operator
   flag again before starting a Turn. The application accepts an approval
   for the last stopped run and one named tool call only. Authenticate
   the operator before you supply that decision.
3. Match the one-call proposal, successful attempt and result in order.
   Check the run, request, path and tool name. Reject an incomplete or
   ambiguous exchange. Copy only the approved arguments and title.
4. Pass a temporary caller-owned Session with the same ID to ReAct.
   It contains only the selected exchange. Append only the new reply's
   `session_entries` to the original Session. A later request cannot get
   the copied pair from normal history. Default projection still excludes
   the stopped request. A second approval of the completed run does nothing.

## Limits

This is a cooperative stop at the answer boundary. A hard
[AgentServer cancellation](../../15_ai_agents/15_05_streaming/README.md)
can discard uncommitted work. Do not reconstruct a read without a
confirmed result. The [elapsed limit](../../../guides/ai/budgets-and-usage.md)
checks admission to the next phase. A tool can finish after that deadline.
The next check stops further work. Give external operations their own
timeouts and idempotency keys. Reconcile an unknown outcome before retrying.

## Core Fit and Gaps

This single-owner example uses the public Session and projection APIs.
It requires no change to ReAct limits. Serialize decisions and save the
new state atomically in an application with concurrent callers. A copy
of old in-memory state cannot enforce one-time authorization after a crash.
For an archive of completed Turns, see the
[long-running Agent](../../20_context_and_memory_flows/20_05_long_running_agent/README.md).

Previous [Generated Approval](../24_10_generated_approval/README.md)

Next [Offline Coding Agent](../24_12_coding_agent/README.md)
