# Debug Flows

This guide shows how to find out why a Flow failed, why a component did not run, or why a run is stuck. Start with the error. Move to the Flow definition, then to telemetry and the Runic workflow.

The examples use one Flow with a deliberate bug: `assign` reads a field that `lookup` does not return.

```elixir
defmodule DebugFlowsGuide.LookupTicket do
  use Jido.Action, name: "debug_flows_guide_lookup_ticket"

  @impl true
  def run(%{ticket_id: ticket_id}, _context), do: {:ok, %{ticket_id: ticket_id, priority: "high"}}
end

defmodule DebugFlowsGuide.AssignTicket do
  use Jido.Action,
    name: "debug_flows_guide_assign_ticket",
    schema: Jido.Joi.object(%{ticket_id: Jido.Joi.string(), owner: Jido.Joi.string()})

  @impl true
  def run(%{ticket_id: ticket_id, owner: owner}, _context), do: {:ok, %{ticket_id: ticket_id, owner: owner}}
end

defmodule DebugFlowsGuide.RouteTicket do
  use Jido.Flow, name: "debug_flows_guide_route_ticket"

  flow do
    step "lookup", action: DebugFlowsGuide.LookupTicket, params: %{ticket_id: input(:ticket_id)}

    step "assign",
      needs: ["lookup"],
      action: DebugFlowsGuide.AssignTicket,
      params: %{ticket_id: input(:ticket_id), owner: result("lookup", :owner)}

    output result("assign")
  end
end
```

## Read the error

Each Flow failure names its component, and each DSL Flow names its source line. Print the details before you add logging.

```elixir
{:error, error} = Jido.Exec.run(DebugFlowsGuide.RouteTicket, %{ticket_id: "t-9"})

%Jido.Error.ExecutionError{
  message: "flow reference path does not exist",
  details: %{
    node: "assign",
    node_path: ["assign"],
    reason: :missing_key,
    ref_type: :result,
    path: [:owner],
    segment: :owner,
    source: %{file: _file, line: _line}
  }
} = error
```

This says `assign` read `result("lookup", :owner)`, and the value has no `:owner` key. [Flow Errors](flow-errors.md) lists the fields for every failure.

A failed run does not log the node or the error, so read the returned error. See [Flow Security](flow-security.md#keep-secrets-out-of-logs) before you ship your logs anywhere.

## Inspect the definition

`Jido.Flow.dependencies/1` shows why each component waits. `needs` holds the explicit order, `references` holds the components read through `result`, and `effective` holds their union.

```elixir
flow = DebugFlowsGuide.RouteTicket.flow()

{:ok, dependencies} = Jido.Flow.dependencies(flow)

%{"lookup" => %{effective: []}, "assign" => %{needs: ["lookup"], references: ["lookup"], effective: ["lookup"]}} = dependencies
```

Source order creates no dependency. If two steps must run in order and neither reads the other, add `needs`.

`Jido.Flow.explain/1` returns the whole definition as data, with components in dependency order. Print it to see the target and params each component really has.

```elixir
{:ok, explained} = Jido.Flow.explain(flow)

["lookup", "assign"] = Enum.map(explained.components, & &1.name)
%{version: 1, kind: :flow, name: "debug_flows_guide_route_ticket", identity: %{digest: digest}} = explained
true = is_binary(digest)
```

`Jido.Flow.validate/1` checks the graph, references, and schemas without loading targets. `Jido.Exec.compile/2` also checks that targets exist and honor the Action contract. Run both on a Flow built from data to separate definition errors from runtime errors.

```elixir
{:ok, %Jido.Flow{}} = Jido.Flow.validate(flow)
{:ok, %Runic.Workflow{}} = Jido.Exec.compile(flow, [])

{:error, %Jido.Error.ValidationError{}} =
  Jido.Flow.new(%{
    name: "debug_flows_guide_bad_reference",
    components: [%{kind: :step, name: "assign", action: DebugFlowsGuide.AssignTicket, params: %{owner: Jido.Flow.Ref.result("missing")}}],
    output: Jido.Flow.Ref.result("assign")
  })
```

## Run one Action alone

`Jido.Exec.run/4` runs one Action through the same isolated path as a one-step Flow. Use it to test the Action away from the larger Flow.

```elixir
{:ok, %{ticket_id: "t-9", owner: "ana"}} =
  Jido.Exec.run(DebugFlowsGuide.AssignTicket, %{ticket_id: "t-9", owner: "ana"})

{:error, %Jido.Error.ValidationError{details: %{errors: [%{path: [:owner]} | _]}}} =
  Jido.Exec.run(DebugFlowsGuide.AssignTicket, %{ticket_id: "t-9"})
```

## Watch a run with telemetry

Attach a handler to the events from `Jido.Telemetry.Exec.event_names/0`. A run emits a Flow span and one Action span per attempt.

```elixir
defmodule DebugFlowsGuide.Trace do
  def handle_event(event, _measurements, metadata, owner) do
    send(owner, {:traced, event, Map.take(metadata, [:node_name, :attempt, :outcome, :retryable?, :error_type])})
  end
end

:telemetry.attach_many(
  "debug-flows-guide",
  Jido.Telemetry.Exec.event_names(),
  &DebugFlowsGuide.Trace.handle_event/4,
  self()
)

{:error, _error} = Jido.Exec.run(DebugFlowsGuide.RouteTicket, %{ticket_id: "t-9"})

:telemetry.detach("debug-flows-guide")

traced = fn traced, seen ->
  receive do
    {:traced, event, metadata} -> traced.(traced, [{event, metadata} | seen])
  after
    50 -> Enum.reverse(seen)
  end
end

events = traced.(traced, [])

[{[:jido, :flow, :start], _} | _] = events
[%{node_name: "lookup", outcome: :ok}, %{node_name: "assign", outcome: :error}] =
  for {[:jido, :action, :stop], metadata} <- events, do: metadata

{[:jido, :flow, :stop], %{outcome: :error, error_type: :execution_error, retryable?: false}} = List.last(events)
```

A retried Action emits a start and stop for each attempt, with `attempt` starting at 0. Normal errors end a span with `outcome: :error`. An attempt that a timeout, a deadline, or an exit stops emits no stop event. The `:exception` event is reserved for a raise, throw, or exit that escapes the span. An Action span covers resolving the component's params, so a failed reference shows up on the `assign` span even though its Action never ran.

Flow spans come from `Jido.Exec.run/4` only. The admitted task reports the Flow span. It can report `outcome: :error` if the Flow execution task exits. A whole-call deadline can interrupt the span. Under a Runner, correlate `[:jido, :action, ...]` events with Runic's `[:runic, :runner, ...]` events through `runnable_id`. See [Telemetry Events](../reference/telemetry-event-reference.md).

## Inspect a direct Runic run

For a run under a `Runic.Runner`, ask the Runner what it is doing. Do not make these calls from inside a Worker hook.

| Question | Call |
| --- | --- |
| Is one observed input finished? | `Runic.Runner.execution/3`, then `Jido.Exec.result/2` |
| Is anything running or did admission stop? | `Runic.Runner.admission_status/2` |
| Has its progress been saved? | `Runic.Runner.persistence_status/2` |
| What does its graph look like? | `Runic.Runner.get_workflow/2` |
| Is its Worker alive? | `Runic.Runner.lookup/2` |
| What runs under this Runner? | `Runic.Runner.list_workflows/1` |

To go through a run one unit at a time, start it with `dispatch_mode: :manual` and call `Runic.Runner.step/2`. See [Direct Runic Execution](managed-execution.md#step-through-a-run).

## Inspect a direct durable Flow

A host can use the same Flow definition for a normal run and a debugging
session. On a named instance with persistence, pass `max_components: 1`
to `Jido.Durable.start/4`, `resume/3` or `signal/5`. Supply the limit on
each call that should stop early. Omit it to continue to the next ordinary
stop. The limit does not change the saved definition.

For example, after a restart, rebuild a reference and inspect the checkpoint
before deciding whether to resume.

```elixir
{:ok, ref} = Jido.Durable.ref(instance, execution_id)
{:ok, saved} = Jido.Durable.inspect_execution(instance, ref)

case saved do
  %{compatibility: :execution_definition_changed} ->
    {:blocked, saved.revision, saved.fingerprint}

  %{state: :ready} ->
    Jido.Durable.resume(instance, ref, max_components: 1)

  %{state: state, confirmed_paths: paths, waits: waits} ->
    {state, paths, waits}
end
```

A positive limit counts root components. Opening a wait counts once.
Delivering a Signal or resolving a timer can complete that wait before the
next component runs. Internal bindings, joins and final output can finish
without using the limit. Retries and work inside a composite belong to
one component. Parallel branches can run in either order. An interrupted
component can repeat work. Require a separate receipt for an external effect.

The saved revision counts storage commits. The sorted `confirmed_paths` list
shows components with saved outputs. A worker can already be active on new
work. Check `status/2` for live activity and handle `:execution_busy` when
another operation owns the reference. If compatibility fails, use the saved
fingerprint to locate a compatible build. Inspection never migrates the run.

### Explain an approval

Find the addressed wait by ID. Multiple waits can match the same Signal
data. Inspect `saved.inputs` for accepted Signal IDs and `saved.resolutions`
for the selected option, resolution time and winning input ID. Both lists
use `wait_id`. The summary omits payloads, match values and caller context.

An approval at the exact deadline can have a receipt even when the timer
wins. The resolution then has a nil input ID. Retry a lost reply with the
original Signal and wait ID. This reuses the input receipt. Each call has a
fresh component limit and can advance the Flow again. For a debugger, inspect
the saved revision before retrying. A new input for a closed wait can return
`:stale_target`. A reused ID with a different input returns
`:conflicting_input_id`. Refresh the wait list after each call.

Action telemetry uses `durable_ref` with `namespace` and `id` for a direct
execution. Group retries by `activation_id` and distinguish each
`attempt_id`. A stop event alone cannot establish that the checkpoint
succeeded. A missing stop leaves the attempt outcome unknown.

### Find stored work

On [native Ecto storage](../storage/ecto-persistence.md#use-native-execution-tables),
call `Jido.Durable.list_executions(instance, filter: :open_waits, limit: 25)`.
Read `entries` and pass each non-nil `next_cursor` as `cursor:` with the same
filter. Use `:ready` for runnable work and `{:due_before, unix_ms}` for
deadlines at or before that UTC time. One execution can match both filters.
The default `:all` includes terminal executions until deletion.

Pages reflect saved state and can change between calls. Recheck a reference
before acting. The host schedules wakeups. When discovery returns
`{:error, :discovery_not_supported}`, keep the references in the host.
A known reference still supports inspection on File and packed storage.

## Find common causes

| Symptom | Likely cause | Check |
| --- | --- | --- |
| `:missing_key` with `ref_type: :result` | The Action output lacks the field | `details.path`, the Action's `output_schema` |
| `:missing_key` with `ref_type: :context` | Context was not passed, or not passed again on resume | `details.path` |
| `"Action output validation must return a map"` from the Flow | `output` is a list or scalar | Wrap it: `output %{items: result("items")}` |
| `:unsupported_host` | A Flow with a wait ran outside a durable Agent | Flow Waits |
| `:execution_active` forever | A manual run needs another `step`, or an Action is blocked | `Runic.Runner.admission_status/2` |
| `:admission_stopped` | A failure elsewhere in the run stopped new units | `causes` from `Runic.Runner.admission_status/2` |
| `:non_portable_durable_value` | Managed data holds a PID, reference, port, or function | `details.path`, `details.type` |
| `:incompatible_target` | The Action module was reloaded after compile | Compile the Flow again |
| A run hangs under `Jido.Exec.run/4` | An Action blocks and no `:timeout` was set | Set `:timeout` |
| An Action ran several times | `max_attempts` retried it, or a resume restarted it | `attempt` in telemetry |
| A step ran earlier than expected | Source order creates no dependency | `Jido.Flow.dependencies/1` |

## Next steps

- [Flow Errors](flow-errors.md) lists each error and its fields.
- [Inspect Flows](../flow-data/flow-inspection.md) covers `Jido.Flow.explain/1` in depth.
- [Test Flows](testing-flows.livemd) turns a fixed bug into a regression test.
