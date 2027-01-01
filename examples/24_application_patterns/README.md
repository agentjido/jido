# 24 Application Patterns

These examples combine earlier public contracts into complete offline
applications.

1. [Approval Workflow](24_01_approval_workflow/README.md).
2. [Inbox](24_02_inbox/README.md).
3. [Runtime Subscription](24_03_runtime_subscription/README.md).
4. [Purpose Loop](24_04_purpose_loop/README.md).
5. [Compensation](24_05_compensation/README.md).
6. [Phoenix LiveView Chat](24_06_phoenix_liveview_chat/README.md).
7. [Recoverable External Delivery](24_07_recoverable_external_delivery/README.md).
8. [Controlled Agent Upgrade](24_08_controlled_agent_upgrade/README.md).
9. [Support Desk](24_09_support_desk/README.md) checks requests and model replies with a custom reasoning Flow.
10. [Generated Approval](24_10_generated_approval/README.md) migrates a workflow macro and restores a pending decision.
11. [Bounded Continuation](24_11_bounded_continuation/README.md) carries one approved read across Turns.
12. [Offline Coding Agent](24_12_coding_agent/README.md) restores a review and checks the file revision before writing.

```sh
mix test.examples examples/24_application_patterns --warnings-as-errors
```
