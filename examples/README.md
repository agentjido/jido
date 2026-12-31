# Jido examples

Start with one expense report. Submit it, decide who must review it, and
see what happens to the saved state when the next request fails.

- [Build the expense application](00_start_here/README.md) in six lessons.
  Use the [Livebook](00_start_here/start_here.livemd) to change inputs and inspect each result.
- [Choose a task](#choose-a-task) if you already know what you want to build.
- [Browse the chapters](#chapters) to look up an API or pattern.

## Run one example

Run commands from the Jido repository root. Run `mix deps.get` once to install
the locked dependencies. The default lessons run locally without a model key.
Distributed tests use BEAM peers on loopback TCP.

```sh
mix test.examples examples/00_start_here/00_05_hosted_agent --warnings-as-errors --trace
```

Follow one request through the [test](00_start_here/00_05_hosted_agent/hosted_agent_test.exs)
and the [Agent](00_start_here/00_05_hosted_agent/hosted_agent.ex).
The test builds a Signal for 12,500 cents. The `submit` route selects
`HostedExpense.Triage`. The Flow selects automatic review. The test compares
the state returned by `Jido.Agent.cmd/3` with the state that AgentServer
commits at revision 1. The second test checks that a failed request leaves
the snapshot unchanged.

When you reuse an example, start with its application modules. Look for
`Code.require_file` in the test or runner to see what else it loads.
The [support guide](support/README.md) identifies the test setup, offline
clients and probes you can replace.

## Choose a task

| I want to… | Start here | Then try |
| --- | --- | --- |
| Process a batch in order | [Map](03_flow_execution/03_05_map/README.md) | [Limit concurrent work and collect errors](03_flow_execution/03_21_ordered_batch/README.md) |
| Pause for approval | [Wait for a Signal](00_start_here/00_06_runtime_inspection/README.md) | [Resume a saved approval](13_durable_execution/13_06_durable_wait/README.md) |
| Cancel a deadline | [Define the chart](11_built_in_capabilities/11_07_statechart_approval/README.md) | [Cancel on confirmation](11_built_in_capabilities/11_10_statechart_deadline/README.md) |
| Wait for named participants | [Collect worker bids with Membership](11_built_in_capabilities/11_15_membership/README.md) | [Use Membership as a release barrier](11_built_in_capabilities/11_16_barrier/README.md) |
| Consume durable Bus records | [Bus delivery](11_built_in_capabilities/11_06_bus_delivery/README.md) | [Recover a lost Bus acknowledgement](11_built_in_capabilities/11_17_bus_receipts/README.md) |
| Recover after a crash | [Replace an Agent process](13_durable_execution/13_02_saved_progress/README.md) | [Restart the BEAM](13_durable_execution/13_03_vm_recovery/README.md) |
| Retry an external write | [Recover an interrupted Flow step](13_durable_execution/13_07_external_uncertainty/README.md) | [Confirm delivery after commit](24_application_patterns/24_07_recoverable_external_delivery/README.md) |
| Give an AI Agent tools | [Run two tools offline](17_ai_reasoning_flows/17_01_react_tool_loop/README.md) | [Read an approved release note](15_ai_agents/15_15_browser_release_notes/README.md) |
| Build a support desk | [Check ticket policy](16_guardrail_flows/16_04_support_desk/README.md) and [select reasoning input](17_ai_reasoning_flows/17_05_custom_reasoning_flow/README.md) | [Restore the ticket and conversation](24_application_patterns/24_09_support_desk/README.md) |
| Build a chat UI | [Phoenix LiveView chat](24_application_patterns/24_06_phoenix_liveview_chat/README.md) | [Recall an old message](20_context_and_memory_flows/20_05_long_running_agent/README.md) |
| Operate a fleet | [Activate guests on demand](13_durable_execution/13_08_waterpark/README.md) | [Measure the fleet](25_operations_and_integrations/25_05_passive_fleet_measurement/README.md) or [upgrade an Agent](24_application_patterns/24_08_controlled_agent_upgrade/README.md) |
| Run on several nodes | [Share an Agent](26_distributed_agents/26_06_native_fixed_home/README.md) | [Recover guests after a crash](26_distributed_agents/26_09_distributed_waterpark/README.md) or [retry one Flow branch](26_distributed_agents/26_10_distributed_flow/README.md) |

## Chapters

Each chapter links to its lessons. Each lesson links to its code and tests.

| Topic | Chapters |
| --- | --- |
| Build an Agent | [00 Start here](00_start_here/README.md) · [01 Actions](01_actions/README.md) · [02 Write Flows](02_flow_authoring/README.md) · [03 Run Flows](03_flow_execution/README.md) · [04 Agents](04_agents/README.md) · [05 Plugins](05_plugins/README.md) |
| Run Agents together | [06 AgentServer](06_agent_server/README.md) · [07 Instances and Catalog](07_instance_catalog_documents/README.md) · [08 Signals](08_signals_and_messaging/README.md) · [09 Dynamic composition](09_dynamic_agent_composition/README.md) · [10 Declared topologies](10_declared_agent_topologies/README.md) · [11 Built-in capabilities](11_built_in_capabilities/README.md) |
| Save and observe work | [12 Persistence](12_persistence/README.md) · [13 Durable execution](13_durable_execution/README.md) · [14 Observability](14_observability/README.md) |
| Add AI | [15 AI Agents](15_ai_agents/README.md) · [16 Guardrails](16_guardrail_flows/README.md) · [17 Reasoning](17_ai_reasoning_flows/README.md) · [18 Model failures](18_model_resilience/README.md) |
| Manage information | [19 Sessions](19_sessions_and_conversations/README.md) · [20 Context and memory](20_context_and_memory_flows/README.md) · [21 Retrieval](21_knowledge_and_rag_flows/README.md) · [22 Evaluation](22_application_evaluation/README.md) |
| Build and operate a system | [23 Collaboration](23_collaborative_agent_systems/README.md) · [24 Applications](24_application_patterns/README.md) · [25 Operations](25_operations_and_integrations/README.md) · [26 Distributed Agents](26_distributed_agents/README.md) |

## Optional Example Explorer

Use the [Explorer](../tools/example_explorer/run.exs) to search lessons, open
source and tests, and run a selected test. Install its optional dependencies
and start it from the repository root.

```sh
JIDO_PLAYGROUND=1 mix deps.get
JIDO_PLAYGROUND=1 mix run tools/example_explorer/run.exs
```

Open [localhost on port 4011](http://localhost:4011). In **Learn**, select
**Hosted Agent**. Submit 12500 and then 0. The failed Turn leaves the revision
unchanged.

In **Browse**, search for `17_01` or **ReAct tool loop**. Open the **Actions**
link. Expand **Read the code** above the source to follow the next step
without leaving the file. Try **Support Desk** or **Read a release note with an AI Agent**
for other interactive demos.

The first test run can take time to compile dependencies. Stop the server
with Ctrl+C twice.

## Check the examples

Run `mix test.examples` for a quick local check. Use `mix test.examples.slow`
for the shared blackboard swarm, saved Agent and VM restart tests, Waterpark,
the [long-running agent](20_context_and_memory_flows/20_05_long_running_agent/README.md)
and [distributed agents](26_distributed_agents/README.md). A chapter, lesson or
file path always selects that path. CI runs the full suite.

```sh
mix test.examples examples/00_start_here --warnings-as-errors
mix test.examples --warnings-as-errors
mix test.examples.slow --warnings-as-errors
mix test.examples.all --warnings-as-errors
```

See the [authoring standards](AGENTS.md) and [SDK findings](core_gaps.md)
before you add or change a lesson.
