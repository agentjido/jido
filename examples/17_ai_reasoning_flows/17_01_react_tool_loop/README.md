# 17_01 ReAct tool loop

Run one complete ReAct tool round with deterministic model output.

## What you will learn

- How a `Jido.AI.Agent` routes a request to the ReAct Flow.
- How one model response expands into bounded parallel tool work.

## Read the code

1. The [runner](simple_agent.exs) calls `SimpleAgent.cmd/3` with a
   request and the [scripted client](react_offline_client.ex).
   The [Agent](simple_agent.ex) selects ReAct and registers two tools.
2. In `generate_text/3`, the first model response requests `add` and
   `multiply`. Find both [Actions](../../support/arithmetic_tools.ex).
   They calculate 2 + 3 and 4 × 5. The [shared client](../../support/offline_inference_client.ex)
   supplies the remaining inference callbacks.
3. The second model response uses the tool results. In the [test](simple_agent_test.exs),
   compare the two results in the returned Session with the final reply.

## Run it

```sh
mix test.examples examples/17_ai_reasoning_flows/17_01_react_tool_loop --warnings-as-errors
mix run examples/17_ai_reasoning_flows/17_01_react_tool_loop/simple_agent.exs
```

Expected result: the runner prints the public ReAct graphs and prepared tools,
requests `add` and `multiply`, and prints `Results: 5 and 20.` The returned
Agent contains the updated Session.

## Important behavior

The local client requests fixed inputs. It reads the two tool results by call
ID, so a change in completion order does not change the answer. No provider
call is necessary.

## Limits

The example proves one bounded tool round. It does not prove provider behavior,
model quality, or recovery after process loss.

## Core Fit and Gaps

Use `preflight/1` to inspect the tools and `cmd/3` to run the request.
The caller must keep the returned Agent. For a hosted commit, see
[offline testing](../../15_ai_agents/15_14_offline_testing/README.md).
The [graph-first guide](../../../guides/ai/graph-first-ai-agents.livemd)
explains why the runner uses the public Agent API.

Next: [Linear reasoning comparison](../17_02_linear_reasoning_comparison/README.md)
