# 18_04 Shared inference budget

A release panel with two reviewers needs eight calls if each statement
triggers two updates. It needs six calls if each round triggers two
updates. With one shared call left, only one reviewer can start.

## Run it

```sh
mix test.examples examples/18_model_resilience/18_04_shared_budget --warnings-as-errors
```

The offline tests compare both schedules and stop a retry and a repair.
The blocked participant has a limit reason. It has no vote.

The `RecordedReviewer` test declares both `Jido.Plugin.InferenceRecording`
and `Jido.Plugin.InferenceBudget`. The first answer is incomplete.
The repair uses a second permit. Replay returns the same answer and usage
without a live client. With one permit, the repair stays unused.

## Read the code

The [tests](example_test.exs) build a list of requests with stable IDs.
[SharedBudget.run/2](example.ex) starts one budget and executes the batch.
The Map gives each request to `Ask`. It forwards the budget in execution
context to the [ReAct Agent](example.ex). The Agent declares
`Jido.Plugin.InferenceBudget`. A missing allowance blocks its first call.
Compare it with the [ordinary reviewer](../support/resilient_agent.ex)
that uses only request limits. The
[scripted client](../support/scripted_inference_client.ex) supplies a
normal response, a rate limit or a truncated answer. It delegates unused
operations to the [offline client](../../support/offline_inference_client.ex).
Check the result for each ID and compare the run report with each
request's attempt count.

The retry test uses the [scripted object operation](../../support/scripted_object.ex).
A timeout consumes the first permit. Ada starts a retry and holds the
last permit while Ben asks to vote. Ben receives a budget error. Compare
the two calls captured by the script with the report. Neither call
reported usage. The [decision trace](../../15_ai_agents/15_16_local_model_actions/README.md)
shows how to display that uncertainty.

## Limits

This is a cost comparison for a fixed plan. The calls are independent.
It does not simulate statements changing later prompts. Each request
starts from a fresh Agent. No candidate state is saved. The local run
ends when the callback returns. A request can hit its own limit first.

## Core Fit and Gaps

A request limit of one allowed one call **per reviewer**. A deadline
bounded elapsed time. The [run budget](../../../guides/ai/budgets-and-usage.md)
reserves the last call across the Map. Token and cost totals can still
cross a threshold when requests finish together. See
[EX-018](../../core_gaps.md#ex-018-shared-inference-limits).

[Previous lesson, failure matrix](../18_03_failure_matrix/README.md)
