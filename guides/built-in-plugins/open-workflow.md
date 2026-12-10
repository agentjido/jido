# Open Workflow

Jido can import a supported profile of Open Workflow Specification (OWS)
1.1.0 as a canonical `Jido.Flow`. Use an imported Flow directly with
`Jido.Exec` or mount a compiled Flow module on an Agent Signal route with
`Jido.Plugin.OpenWorkflow`.

This capability is experimental. It uses trusted deployment-authored
workflow definitions. Install `jq` on the execution host when a workflow uses
expressions. The subprocess implementation also uses a POSIX shell for its
CPU time limit.

## Compile one document

Pass a string-keyed map to `Jido.OpenWorkflow.compile/2` or one YAML or JSON
document to `Jido.OpenWorkflow.from_yaml/2`.

```elixir
{:ok, flow} = Jido.OpenWorkflow.from_yaml(File.read!("workflow.yaml"))
{:ok, result} = Jido.Exec.run(flow, %{"ticket" => "T-42"})
```

The functions compile and validate the supported structure without running
task Actions. If compilation fails, the error includes `details.path` and
`details.ows_reason`. Jq compiles and evaluates each expression when the
selected task needs it. A jq fault returns an OWS error document in
`details.ows_error`.

A successful object result is a normal map. A successful list, scalar, or
null result is a `Jido.Action.Output.raw/2` envelope. Exec returns Signal
Directives as effects. The caller owns their dispatch.

Use the normal Flow codec to store an imported Flow. A trusted Catalog
resolves its schemas and Action modules.

## Mount a Flow on an Agent

Define a normal Flow module and import the document as its complete body.

```elixir
defmodule MyApp.TriageFlow do
  use Jido.Flow, name: "triage", extensions: [Jido.OpenWorkflow.Extension]

  flow do
    open_workflow_file("triage.yaml", calls: %{"escalate" => MyApp.Escalate})
  end
end

defmodule MyApp.TriageAgent do
  use Jido.Agent,
    name: "triage_agent",
    plugins: [
      {Jido.Plugin.OpenWorkflow, %{workflow: MyApp.TriageFlow, signal: "ticket.triage.requested"}}
    ]

  routes do
    signal_source "/agents/triage"
  end
end
```

`open_workflow_file/2` reads a path relative to the module source. The
compiler tracks the file as an external resource. Use `open_workflow/2` for
inline source. A registered call receives the evaluated `with` map and runs
through the normal Action validation boundary. Supply HTTP, OpenAPI, or other
service connectors as application Actions.

The Plugin contributes one exact request route to the Flow module. Supply an
Agent `signal_source` for replies. Use an object workflow output for the
reply data. The reply type defaults to the request type followed by
`.completed`. Set `:reply` to select another type and `:as` to name the
route. The route preserves Agent state. AgentServer dispatches returned
`emit` Directives after a successful Turn commit. Configure Jido Signal
dispatch for event delivery.

## Profile limits

| Supported | Limits |
| --- | --- |
| `set`, nested `do`, `switch`, `if`, and named `then` destinations | Acyclic task paths. Destinations stay in their own scope. `exit` leaves that scope and `end` stops the workflow. |
| `input.from`, `output.as`, and `export.as` | String expressions or object templates. Workflow input at the Jido boundary is an object. JSON Schema validation and the full OWS runtime descriptors remain outside this profile. |
| `for` | At most 64 items, with one `set` task per item and implicit continuation. Jido lowers the fold to a native Reduce component. |
| `try` and `catch` | Static `errors.with` filters, one lexical `as` binding, optional handler tasks, and an optional `catch.then`. The handler receives the original try input. |
| Competing `fork` | `compete: true`. The first successful branch supplies the output and effects. Exec cancels the remaining owned branch work. If every branch fails, the first declared branch supplies the error. |
| `raise` | Inline error with a type and integer status. |
| `emit` | Basic CloudEvent properties with a source and type. Jido handles delivery after the Agent Turn commits. |
| `call` | Explicit Action registry. For a registered `http` call, Jido substitutes scalar task-input values in simple endpoint URI placeholders. The registered Action owns request execution and result handling. |

Try and competing fork use native Scope components with nested Flows. A
catch can handle workflow and connector faults. Host configuration errors,
such as a missing `jq`, continue out of the scope. To supply HTTP
status and title for a catch filter, return a Jido error with a string-keyed
`details.ows_error` map from the registered Action. The importer adds the
task instance path when the connector leaves it out.

Fork uses the host concurrency limit. With one slot, branches run in declared
order until one succeeds. Set `max_concurrency` on `Jido.Exec.run/4` to control
the limit for standalone runs. A skipped branch returns its input and can win.

The profile rejects noncompeting forks, `catch.when`, `catch.exceptWhen`,
retries, `listen`, `wait`, `run`, schedules, catalogs, and secrets. A Scope
does not suspend or hand off. Run only Actions whose external effects are
safe to start in every competing branch. Losing results and pending Jido
Directives are discarded.

The importer limits source size and YAML nodes. It limits scope depth and the
number of task nodes. The jq adapter limits input, filter text, output, CPU
time, and elapsed time per expression. Runtime input stays JSON data and
never becomes jq source. The adapter requires a trusted jq binary and
trusted workflow definitions.

See the [Agent route example](https://github.com/agentjido/jido/blob/main/examples/11_built_in_capabilities/11_12_open_workflow_route/README.md)
and the [batch example](https://github.com/agentjido/jido/blob/main/examples/11_built_in_capabilities/11_13_open_workflow_batch/README.md).
