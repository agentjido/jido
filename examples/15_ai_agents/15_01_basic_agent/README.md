# 15_01 Basic AI Agent

Ask “What is OTP?” and get the reply “OTP is a runtime for reliable systems.”
The example uses a local client and needs no API key.

## Run it

```sh
mix test.examples examples/15_ai_agents/15_01_basic_agent --warnings-as-errors
```

## Read the code

1. In [the Agent](agent.ex), the `ai` block selects ReAct, a model name
   and instructions. The first [test](basic_agent_test.exs) checks these
   defaults with `explain/0`.
2. The second test builds a request with `request_signal!/1`. It sets the
   answer in `options.offline_response`. The [offline client](../../support/offline_inference_client.ex)
   reads this option in `generate_text/3`.
3. Keep `context: %{jido_ai_inference_client: OfflineInferenceClient}`
   on the call to `cmd/3` to run offline. Read the text in `reply.data.output`.
   The original Agent has no Session. The returned Agent has a new Session.

## Limits

A model name alone does not select the offline client. The test checks the
Agent and reply using a fixed answer. It does not check a live model.
For a hosted commit, see [Offline Testing](../15_14_offline_testing/README.md).

[Previous: Observability](../../14_observability/README.md) |
[Next: Action and Flow tools](../15_02_tool_flow/README.md)
