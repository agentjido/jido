# 11_12 Route a ticket with Open Workflow

Route a ticket Signal to an imported Open Workflow document and return the
queue selected by the document.

## What you will learn

- Import a workflow into a Flow module and mount it with a Plugin.
- Register an application Action for a workflow call.
- Run the same Flow with Exec and AgentServer.

## Read the code

The [test](example_test.exs) imports the [YAML workflow](fixtures/triage.yaml)
and maps `escalate` to the [Action](example.ex). Compare the direct Flow result
with the reply from the hosted Agent. The final test omits the mapping to show
where import fails.

## Run it

Install jq and run this command from the Jido root.

```sh
mix test.examples examples/11_built_in_capabilities/11_12_open_workflow_route --warnings-as-errors
```

An urgent ticket returns `urgent`. A routine ticket returns `standard`.
The import rejects a call with no registered Action. The test stops the
Agent after the requests complete.

## Limits

The example uses local Actions. The Flow returns object reply data and
keeps Agent state. For the supported import profile, see the
[Open Workflow guide](../../../guides/built-in-plugins/open-workflow.md).

## Core Fit and Gaps

The Flow Extension and Plugin route use normal Flow compilation and normal
Agent replies. The application owns the registered Action. Richer routing
and workflow lifecycle features require additional proof.

[Previous example](../11_11_shared_blackboard/README.md) · [Next example](../11_13_open_workflow_batch/README.md)
