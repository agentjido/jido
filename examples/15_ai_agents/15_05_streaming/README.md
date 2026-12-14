# 15_05 Streaming

Set `stream: true` on a normal AI request. The model call emits ordered Jido
Signals for start, chunks, completion, or failure. The final materialized
response still commits one assistant message.

## What you will learn

- How stream lifecycle Signals keep an explicit order and sequence.
- Why only final successful output enters the Session.

## Read the code

The [test](streaming_test.exs) asks [AIModel](../../../test/support/jido_examples/ai_model.ex) for “Streamed answer”.
Follow `stream: true` to the [Agent](agent.ex). The test passes its own PID
in the execution context. `receive_stream/0` collects the transient Signals.
Compare their sequence numbers with the single assistant message that
`Projection.messages/1` reads from the returned Session.

## Run it

```sh
mix test.examples examples/15_ai_agents/15_05_streaming --warnings-as-errors
```

Expected result: start, chunk, and completion Signals are ordered, and one
assistant message commits.

## Important behavior

The test uses a local PID for one direct call. For a hosted stream,
failure handling and reconnection, see [LiveView Chat](../../24_application_patterns/24_06_phoenix_liveview_chat/README.md).

## Limits

Stream chunks are transient delivery data. Only the final successful response
enters the Session, and a lost subscriber does not receive old chunks.

## Core Fit and Gaps

Streaming uses normal Signals and the same final Session commit boundary.
Transient chunks are intentionally outside durable Session history.

Previous: [Limits and tool policy](../15_04_controls/README.md) | Next: [Request contract](../15_06_request_contract/README.md)
