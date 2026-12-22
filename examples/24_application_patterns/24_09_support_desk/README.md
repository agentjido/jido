# 24_09 Support Desk

Build a ticket assistant that checks a request before it starts a model Turn,
uses a tool for troubleshooting, and checks the reply before release.

## Try it

In the [Example Explorer](../../README.md), open **Browse**, search for
**Support Desk**, and select this lesson. Send the sample printer question.
The scripted model calls one tool and replies with the verified next step.
Select **Claim the ticket is resolved** and send the question again while the
ticket is open. The guard blocks the claim. **Mark resolved** and **Request
human support** send separate ticket-control Signals.

## Read the code

1. In the [test](support_desk_test.exs), find the request that starts
   with “My printer is offline.” The caller sends `request_signal!` to the
   hosted [ticket Agent](support_desk.ex). Its `ai` block selects `Reasoning`.
2. In the [reasoning Flow](reasoning.ex), `Admit` keeps only the text before
   “ Also, ”. `Expand` sends an accepted excerpt to ReAct. It sends other
   requests to `Reject` without starting a model call.
3. The [scripted client](scripted_client.ex) requests `Troubleshoot` from
   the Agent file. Its next response is “Check the printer cable.” The
   [shared client](../../support/offline_inference_client.ex) supplies the
   other inference callbacks.
4. Back in the Agent, `CheckReply` compares the text with the ticket status.
   Only the separate `SetStatus` route can change that status. The test
   blocks a false claim, escalates the ticket and restores the approved
   conversation at the same Address.

Reuse the Agent and Flow. Replace the scripted client and the printer
lookup with your services. For smaller examples, see [stock guards](../../16_guardrail_flows/16_04_support_desk/README.md)
and [custom reasoning input](../../17_ai_reasoning_flows/17_05_custom_reasoning_flow/README.md).

## Run it

```sh
mix test.examples examples/24_application_patterns/24_09_support_desk --warnings-as-errors
```

The [test](support_desk_test.exs) checks off-topic rejection before Session
creation, excerpt selection, one tool call in two model calls, blocked output,
and restoration of the ticket and approved conversation at the same Address.

## Limits

Admission recognizes a small support vocabulary and an explicit mixed-message
separator. The output guard checks specific claims. Both are local examples of
policy boundaries. The tool provides advice. The escalation status has no
external queue or notification. The Explorer keeps the demo ticket in memory.

## Core Fit and Gaps

The custom Flow uses Invoke to choose a blocked result or continue into the
public ReAct Flow. The ReAct output guard checks the answer before the Session
commits. The application disables provider streaming and uses one tool round,
at most two model calls, and zero retries. The ticket Agent owns both the
conversation and status. The first approved answer and each ticket control
commit in separate Turns. The integration test uses ETS to preserve both
across Agent process replacement. Production admission, policy and delivery
remain application responsibilities.

Previous: [Controlled Agent Upgrade](../24_08_controlled_agent_upgrade/README.md)

Next: [Generated Approval](../24_10_generated_approval/README.md)
