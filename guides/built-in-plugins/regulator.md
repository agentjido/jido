# Check a condition and repair drift

Use `Jido.Regulator` to check a condition once or at regular intervals.
The default mode is `:observe`. A control with no `fix` stays read-only in
both modes.

## Try a local check

This check reads the maximum number of jobs that can run at the same time.
The Elixir Agent holds the current setting. No network access is necessary.

```elixir
defmodule CheckQueue do
  alias Jido.Joi

  use Jido.Action,
    name: "check_queue",
    schema: Joi.object(%{maximum: Joi.integer() |> Joi.min(1)}),
    output_schema: Jido.Regulator.check_schema()

  def run(%{maximum: max}, %{queue: queue}) do
    case Agent.get(queue, & &1) do
      n when is_integer(n) and n > 0 ->
        {:ok, %{compliant: n <= max, evidence: %{actual: n}}}

      _ -> {:error, :unavailable}
    end
  end
end

defmodule SetQueue do
  alias Jido.Joi

  use Jido.Action,
    name: "set_queue",
    schema: Joi.object(%{maximum: Joi.integer() |> Joi.min(1)})

  def run(%{maximum: max}, %{queue: queue, regulator: %{evidence: %{actual: n}}}) do
    Agent.get_and_update(queue, fn
      ^n -> {{:ok, %{}}, max}
      current -> {{:error, :conflict}, current}
    end)
  end
end

defmodule QueueControls do
  use Jido.Regulator

  every 1_000
  mode :enforce

  control :concurrency do
    check CheckQueue
    fix SetQueue
    params maximum: 8
  end
end

{:ok, queue} = Agent.start_link(fn -> 12 end)
context = %{queue: queue}
%{concurrency: %{status: :drift}} = Jido.Regulator.run(QueueControls, context: context)

opts = [context: context, allow: [concurrency: SetQueue]]
%{concurrency: %{status: :repaired, verification: %{evidence: %{actual: 8}}}} =
  Jido.Regulator.run(QueueControls, opts)
```

`run/2` checks each control once and permits at most one fix per control.
A pack used only for this operation can omit `every`. The caller must limit
attempts across calls.

## Start a watcher

```elixir
defmodule QueueWatcher do
  use Jido.Agent, name: "queue_watcher", plugins: [Jido.Plugin.Regulator]
  regulate QueueControls
end

{:ok, _} = Jido.start_link(name: QueueDemo)
{:ok, pid} = Jido.start_agent(QueueDemo, QueueWatcher,
  id: "queue",
  plugin_runtime_options: [{Jido.Plugin.Regulator, opts}]
)
:ok = Jido.AgentServer.await_ready(pid)
Agent.update(queue, fn _ -> 16 end)
```

The first check waits one interval. Inspect the committed reports after
the next check. The count of verified repairs increases to one.

```elixir
report = Jido.AgentServer.snapshot(pid).agent.state.regulator
report.controls.concurrency
```

Stop the watcher and queue when you finish.

```elixir
:ok = Jido.stop_agent(QueueDemo, pid)
Agent.stop(queue)
Supervisor.stop(QueueDemo)
```

Use one pack per Agent. Put controls with the same interval and mode in
that pack. `regulate` installs the static `Jido.Plugin.Timer` interval
with job ID `:heartbeat`. A separate Timer declaration causes a compile
error. Use another Agent if you need a different static interval.

## Declare checks inline

Write the same declarations inside `regulate` for a single Agent.
This example uses the queue check above and observes only.

```elixir
defmodule QueueObserver do
  use Jido.Agent, name: "queue_observer", plugins: [Jido.Plugin.Regulator]

  regulate do
    every :timer.minutes(5)

    control :concurrency do
      check CheckQueue
      params maximum: 8
    end
  end
end
```

For a branch protection pack with application-owned GitHub targets, see
`Jido.Regulator`. Core supplies no GitHub client.

## Check the evidence and the authority

Use trusted Action or Flow modules. Both receive only the declared params
and the host context through `Jido.Exec`. A fix also receives the original
check result in `context.regulator`. A check must perform reads only. Core
cannot prevent I/O inside application code. It discards returned effects
and handoffs. It treats a check that returns them as unknown.

Return an explicit boolean `:compliant`. You can include a nonempty
`:evidence` map and a `:guidance` string. The map must contain portable
data with no structs, `nil` or `:unknown`, even in nested values. Keep credentials out of
params and results. Validate domain fields in the check. Include a version
or observed value that the fix can compare atomically. A false verdict
without evidence reports drift and permits no write. A failed check or
malformed evidence gives `:unknown`.

The host must select an exact control name and fix module in `:allow`.
Only `:enforce` permits a fix. Keep the grant and transient services in
the host options. Signal data and caller context cannot grant authority.
Restrict access to the Agent because callers can request an extra tick.

## Interpret a live report

Timer sends `jido.regulator.tick`. The Turn commits `pending: true`
before any target runs. A second Signal, `jido.regulator.report`, asks
the Agent to collect the matching result from its Plugin runtime. The
next tick can also collect it. Inspect `ticks`, `pending`, and each
control's `last`, `last_attempt`, `attempts`, `repairs` and `paused`.

| Status | Meaning |
| --- | --- |
| `:met` | The condition holds. |
| `:drift` | The condition fails. Check the grant, evidence, pause and rate limit. |
| `:unknown` | The check failed or returned invalid data. |
| `:repaired` | The fix succeeded and a fresh check confirmed compliance with evidence. |
| `:conflict` | The fix reported a concurrent change. |
| `:failed` | The fix failed or the fresh check still showed drift. |
| `:unverified` | The fresh check lacked evidence or the previous batch was lost. |

The Plugin limits each control to three attempts per rolling minute. If
verification cannot confirm compliance, writes pause until a fresh compliant
reading with evidence. A lost batch pauses all controls. Keep fixes
idempotent. A crash after a write can lose its result. A fresh Agent
starts with new counters. Use a single owner for each condition.

The live Plugin skips Timer ticks scheduled before the previous batch
finished. A manual Signal without a schedule still requests a check.

Targets run sequentially with a 1,500 ms deadline per invocation.
The Plugin reserves 100 ms of the directive deadline to publish the batch.
Checks with no time left return `:unknown`. A repair needs 3,000 ms
remaining for the fix and the verification. Otherwise the observation
reports `limited: true` and the Plugin skips the write. Allow
enough AgentServer `:directive_timeout` for the entire pack, including
fixes and verification. A timeout cannot undo an external write.
