# 15_05 Streaming

Set `stream: true` on a normal AI request. The model call emits ordered Jido
Signals for start, chunks, completion, or failure. The final materialized
response still commits one assistant message.

## What you will learn

- How stream lifecycle Signals keep an explicit order and sequence.
- Why only final successful output enters the Session.
- How to show tool progress for two concurrent requests.

## Read the code

The [test](streaming_test.exs) asks [AIModel](../../../test/support/jido_examples/ai_model.ex) for “Streamed answer”.
Follow `stream: true` to the [Agent](agent.ex). The test passes its own PID
in the execution context. `receive_stream/0` collects the transient Signals.
Compare their sequence numbers with the single assistant message that
`Projection.messages/1` reads from the returned Session.

The [tool progress test](tool_progress_test.exs) runs two hosted requests.
Each request has its own receiver. Follow [Progress.run/3](tool_progress.ex)
from the request Signal to the tool guard, the read Action and the result
handler. Both requests use the same three provider IDs.

## Run it

```sh
mix test.examples examples/15_ai_agents/15_05_streaming --warnings-as-errors
```

The first test commits one answer. The two hosted requests each make two
model calls. Each tool has one terminal event. Cancellation removes the
handler for that request.

## Important behavior

The test uses a local PID for one direct call. For a hosted stream,
failure handling and reconnection, see [LiveView Chat](../../24_application_patterns/24_06_phoenix_liveview_chat/README.md).

Use a fresh request Signal for each operation. The example sets the Turn ID
to the request ID. Each model call has its own `stream_id` and starts its
sequence at zero. Separate these streams before you order their chunks.

| UI event | Source | Meaning |
|---|---|---|
| `proposed` | Streamed tool chunk with an ID | The model asked for a read. It has no approval yet. |
| `started` | Read Action | The guard allowed the read. The Action received `context.jido_tool_call_id`. |
| `refused` | Tool result with `rejection_stage: :tool_call` | The guard prevented execution. |
| `failed` | Other error result | The read failed or its result was withheld. |
| `finished` | Successful tool result | ReAct recorded a result for the next model call. |

The tool result handler listens to `[:jido, :ai, :tool, :result]` and
checks both request and Turn IDs. Only the event, IDs and stream sequence
can reach the UI. The example keeps arguments, text and results out of the
UI messages. It adds no payloads to telemetry. An output guard can suppress
chunks. In that case, do not depend on a proposal event.

The example permits one tool round and three calls. Use the request ID
and call ID as the UI key here. Include the tool round for longer runs.
Update the same row for repeated chunks. A confirmed replay can report a
result with the current call ID without a second Action start. A terminal
tool event does not confirm that the whole Turn committed.

## Limits

Stream chunks are transient delivery data. Only the final successful response
enters the Session, and a lost subscriber does not receive old chunks.
The in-memory example detaches its own handler when the call returns or
exits. An explicit Turn cancellation can leave a proposal without a result.
Clear pending rows on cancellation. A caller timeout alone does not stop a
Turn. Use committed state to rebuild the UI after a disconnect.

## Core Fit and Gaps

Streaming uses normal Signals and the same final Session commit boundary.
Transient chunks are intentionally outside durable Session history.

Previous: [Limits and tool policy](../15_04_controls/README.md) | Next: [Request contract](../15_06_request_contract/README.md)
