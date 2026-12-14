# 19_07 Persistence and restoration

This lesson snapshots and restores an AI Agent with its complete Session.

## What you will learn

- `Jido.Persistence.snapshot/2` captures portable Agent definition and state.
- Restore uses the saved definition and retains the Session and Thread.

## Read the code

The [test](persistence_and_restoration_test.exs) asks the Agent to
remember an exchange. The [offline client](../../support/offline_inference_client.ex)
replies “Exchange recorded.” Follow the candidate returned by `cmd/3` through
[`Restoration.snapshot/1` and `restore/1`](persistence_and_restoration.ex).
The test compares the complete Agent values, then reads both messages
from the restored Session.

## Run it

`mix test.examples examples/19_sessions_and_conversations/19_07_persistence_and_restoration --warnings-as-errors`

Expected result: the restored Agent equals the candidate Agent and projects the
same user and assistant messages.

## Limits

`cmd/3` returns a candidate Agent. The caller takes a snapshot in memory.
This example starts no AgentServer and writes no storage record.
For storage and recovery, see [Persistence](../../12_persistence/README.md)
and [Durable execution](../../13_durable_execution/README.md).

[Previous: Reply ownership with call, submit, and cast](../19_06_request_modes/README.md) |
[Next: Non-AI Session use](../19_08_non_ai_session/README.md)
