# 19_06 Reply Ownership with Call, Submit, and Cast

This lesson runs one offline AI Agent through AgentServer call, submit, and cast.

## What you will learn

- `call` and `submit` have a reply owner and return a committed Turn result.
- `cast` has no reply owner, so its AI Turn can commit Session state but cannot
  return its Reply to the caller.

## Read the code

The [test](request_modes_test.exs) starts the [Agent](request_modes.ex)
and supplies the [offline client](../../support/offline_inference_client.ex)
in context. `call` returns the reply directly. `submit` returns a handle
for `await`. After `cast`, the test uses `quiesce` before taking a snapshot.
Compare the three Thread revisions to see that each request changed the Session.

## Run it

`mix test.examples examples/19_sessions_and_conversations/19_06_request_modes --warnings-as-errors`

Expected result: all three modes advance the Session. Call and submit return
their replies, while cast returns only `:ok`. The test stops the Agent.

## Important behavior

AgentServer serializes accepted Turns. Submit returns a pending handle that the
caller can await.

## Limits

This lesson does not prove multi-node ordering or durable pending handles.

## Core Fit and Gaps

The public request modes make reply ownership explicit. A browser application
must keep its own request correlation and reconnect policy.

[Previous: Failed and incomplete exchanges](../19_05_request_modes/README.md)

[Next: Persistence and restoration](../19_07_persistence_and_restoration/README.md)
