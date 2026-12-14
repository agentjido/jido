# 16_04 Check ticket policy with stock ReAct

Give the same proposed answer to two Agents. Only the Agent with a resolved
ticket can say “Your ticket is resolved.”

## Run it

```sh
mix test.examples examples/16_guardrail_flows/16_04_support_desk --warnings-as-errors
```

## Read the code

1. In the [test](support_desk_test.exs), `request/3` passes a fixed answer
   to the [offline model client](../../support/offline_inference_client.ex).
   The test supplies the ticket status when it creates each Agent.
2. Find `jido_react_guards/0` in [SupportDesk](support_desk.ex). It selects
   two Actions. `CheckScope` blocks the stock price question before model
   work. `CheckTicket` compares the answer with `agent_state.ticket_status`.
3. Compare the last two assertions. The open ticket blocks the claim.
   The resolved ticket allows the same words.

## Limits

The checks use a small vocabulary and two specific phrases. Use an
application policy for real tickets. A reply cannot change ticket status.

## Core Fit and Gaps

The stock ReAct guards suffice for these checks. For a separate admission
step, a tool call and ticket controls, see the [complete Support Desk](../../24_application_patterns/24_09_support_desk/README.md).

[Previous: Human review](../16_03_human_review/README.md) |
[Next: ReAct tool loop](../../17_ai_reasoning_flows/17_01_react_tool_loop/README.md)
