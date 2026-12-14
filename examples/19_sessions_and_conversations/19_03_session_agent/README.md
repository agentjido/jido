# 19_03 AI conversation projection

This lesson runs one offline AI Turn and projects the resulting Session into
the complete messages that a later model call can see.

## What you will learn

- The AI Agent owns the canonical Session in portable Agent state.
- AI projection includes completed user and assistant messages and excludes
  feature observations.

## Read the code

The [test](session_agent_test.exs) starts with `session: nil` and asks
the [Agent](session_agent.ex) what a Session owns. The [offline client](../../support/offline_inference_client.ex)
returns “A Session owns one Thread.” Pass `next.state.session` to
`Projection.messages/1`. Check the user question and assistant answer
in that order.

## Run it

`mix test.examples examples/19_sessions_and_conversations/19_03_session_agent --warnings-as-errors`

Expected result: the first successful offline Turn creates a Session and
projects one complete user and assistant exchange.

## Important behavior

The caller keeps the Agent returned by `cmd/3`. For a hosted commit, see
[reply ownership](../19_06_request_modes/README.md).

## Limits

This lesson does not test history windows, persistence, or concurrent requests.

## Core Fit and Gaps

The AI Agent, Session, and public Thread projection compose cleanly. The
application must still decide which projection is safe for each external UI.

[Previous: Session values](../19_02_session_value/README.md)

[Next: Conversation history](../19_04_conversation_history/README.md)
