# 06_06 Turn Control

Public status data identifies active work for precise precommit cancellation.

## What you will learn

- How `AgentServer.status/2` exposes a stable active Turn ID.
- How `cancel_turn/3` cancels only the matching active Turn.
- How a stale Turn ID fails without changing active work.
- Why precommit cancellation keeps the last committed snapshot.

## Read the code

The [first test](turn_control_test.exs) sends `report` to the
[example Agent](turn_control.ex). Its completed list contains that name
at revision 1.

The cancellation test uses `TurnControlBlockingAgent` in the test file.
A [barrier](../../../test/support/jido_agent_server/runtime_barrier.ex)
holds its Action before commit. Compare the stale ID with the active ID
from `status/1`. When cancellation succeeds, the list stays empty at
revision 0. The barrier is only for the test.

## Run it

```sh
mix test.examples examples/06_agent_server/06_06_turn_control --warnings-as-errors
```

Expected result: status reports the active Turn. A stale ID is rejected. The
matching cancellation returns `:ok`, and the snapshot stays at revision zero.

## Important behavior

Use the Turn ID from the public `status/2` map when cancellation must not affect
later work. The active summary is `nil` when no Turn is active.

Cancellation can stop eligible admission or Action work before commit. It does
not undo completed Action I/O, reverse a completed commit, or reverse an
external Directive that already ran.

## Limits

Cancellation is not a transaction for external systems. An application must
make external operations idempotent when a retry is possible.

`cancel/2` targets whichever eligible Turn is active when the Server handles
the request. `cancel_turn/3` also checks the supplied ID, so a delayed request
cannot cancel a later Turn. A different active ID returns `{:error, :stale_turn}`. An idle Server
returns `{:error, :not_running}`. Commit in progress returns
`{:error, :commit_in_progress}`. Neither API reverses committed effects.

Previous: [Commit Before Effects](../06_05_commit_before_effects/README.md) | Next: [Managed Jobs](../06_07_managed_jobs/README.md)

`quiesce/2` closes admission, rejects queued Turns with `:quiesced`, and waits
for active work and effects. Reads remain available. With `active: :cancel`,
eligible work stops before commit. `resume/2` opens admission after the Server
settles. Rejected queued work does not run on resume. The tests prove both
finish and cancel policies through public status and snapshots.

```elixir
:ok = Jido.AgentServer.quiesce(server)
Jido.AgentServer.snapshot(server)
:ok = Jido.AgentServer.resume(server)
```
