# What to reuse from a lesson

Start at the call in the test or runner. Follow the Signal to the Agent
route or the input to the Flow. Read the assertion to see the result.
Keep the application definitions you need. Replace the test setup with the
services and supervision in your application.

## Where a file comes from

Read paths in `Code.require_file(path, __DIR__)` relative to the file that
calls it. From a numbered lesson, `support/` belongs to that lesson,
`../support/` belongs to its chapter and `../../support/` is this directory.

| When you see | What it supplies |
| --- | --- |
| [Arithmetic tools](arithmetic_tools.ex) | The `add` and `multiply` Actions. The Agent registers them by module. |
| [Offline inference client](offline_inference_client.ex) | Fixed model responses. The caller supplies the client in execution context. See [offline testing](../15_ai_agents/15_14_offline_testing/README.md). |
| [Scripted object operation](scripted_object.ex) | Captures synthetic requests in memory and returns one reply per call. The script checks the call count. |
| [Job runner](job_runner.exs) | A test barrier that holds a job until the test releases it. |
| [Link test](lesson_links_test.exs) | Checks the index, neighboring lessons and file references when you run the examples. |
| [Migration guide checks](migration_guides.exs) | Runs the migration and AI testing examples from the guides with the offline client. Run `MIX_ENV=test mix run examples/support/migration_guides.exs` from the repository root. |

Follow [one delivery](../24_application_patterns/24_07_recoverable_external_delivery/README.md)
from the [Agent](recoverable_delivery/recoverable_delivery.ex) to the
[Plugin](recoverable_delivery/delivery_plugin.ex). The [worker](recoverable_delivery/delivery_worker.ex)
reads pending work and calls the [sink](recoverable_delivery/sink.ex).
Replace the [in-memory sink](recoverable_delivery/memory_sink.ex) with a
service that can recognize repeated effect IDs.

## What the test starts for you

Mix compiles the following helpers from `test/support/`. They are specific
to this checkout. You can run the [Hosted Agent test](../00_start_here/00_05_hosted_agent/hosted_agent_test.exs)
to see the instance and Agent start without these helpers.

| Helper | Purpose |
| --- | --- |
| [Jido.Test.Case](../../test/support/jido_agent_server/case.ex) | Starts an isolated instance and supplies `%{jido: instance}`. Look here for `restart_jido!` and `unique_id`. |
| [Agent.Case](../../test/support/jido_agent/case.ex), [BasicSDKCase](../../test/support/jido_agent/basic_sdk_case.ex) and [WorkflowSDKCase](../../test/support/jido_agent/workflow_sdk_case.ex) | Supply `start_agent!` and assertions. WorkflowSDKCase also defines the service that records calls. |
| [FeatureSDKCase](../../test/support/jido_agent/feature_sdk_case.ex) and [ExampleRuntime](../../test/support/jido_agent_server/example_runtime.ex) | Observe activation and Plugin processes. Use public AgentServer status and snapshots in your own application. |
| [WaitHost](../../test/support/jido_exec/wait_host.ex) and [RunnerHarness](../../test/support/jido_exec/runner_harness.ex) | Control execution in tests. See [durable execution](../13_durable_execution/README.md) for application hosting. |
| [AIModel](../../test/support/jido_examples/ai_model.ex) | Supplies ReqLLM responses to tests that use Mimic. |
| [PeerCase](../../test/support/jido_agent_server/peer_case.ex) and [peer controls](../26_distributed_agents/support/peer_hosts.exs) | Start isolated BEAM peers, run calls on them and stop them after the test. |

[Return to the examples](../README.md)
