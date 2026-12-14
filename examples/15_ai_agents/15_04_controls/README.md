# 15_04 Limits and tool policy

Use ordinary Jido Actions for local admission checks. Use ReAct `limits` and
the request `tool_policy` for model calls, tool rounds, elapsed time, and tool
visibility. This is the current graph-first control surface.

## What you will learn

- How to call the admission Action separately from inference.
- How explicit limits and tool policy bound a ReAct request.

## Read the code

The first [test](controls_test.exs) runs [`MemberOnly`](agent.ex) directly
through `Jido.Exec`. A missing role produces `:access_denied`. The last
test sends a separate request with tools disabled. [AIModel](../../../test/support/jido_examples/ai_model.ex) supplies the
answer. Check `reply.data.tool_calls == 0`. The application must run the
membership check itself if it needs to restrict access before inference.

## Run it

```sh
mix test.examples examples/15_ai_agents/15_04_controls --warnings-as-errors
```

Expected result: allow and deny paths are explicit, limits normalize, and a
request can disable all tools.

## Important behavior

Controls are normal Action and request data, not hidden middleware.

## Limits

These are per-request bounds. Jido does not add a hidden cross-request circuit
breaker, provider router, or tenant authorization policy.

Previous: [Structured output](../15_03_structured_output/README.md) | Next: [Streaming](../15_05_streaming/README.md)
