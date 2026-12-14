# 06_07 Managed Jobs

An Agent commits portable job intent before a supervised Plugin starts linked work.

## What you will learn

- How a Plugin runtime owns linked Tasks and returns terminal Signals.
- How a `{module, client}` port keeps runtime services out of Agent state.

## Read the code

1. In the [test](managed_jobs_test.exs), compare `ManagedJobs.cmd` with
   `AgentServer.call`. The [Agent](managed_jobs.ex) returns a job intent
   with value 3. Only the hosted Turn starts work after commit.
2. The [runtime](job_runtime.ex) selects a runner from `context.job_runner`.
   The [test runner](../../support/job_runner.exs) pauses the worker so the
   test can inspect `:running` at revision 1.
3. The test sends `{:finish, {:ok, "artifact:6"}}` and waits for `:completed`.
   Use the local `DoubleJobRunner` for normal execution. The barrier belongs
   to the test.

## Run it

```sh
mix test.examples examples/06_agent_server/06_07_managed_jobs --warnings-as-errors
```

Expected result: job intent commits before work starts, completion arrives in a
later Turn, and cancellation stops an active Task.

## Important behavior

Pure Agent evaluation returns portable intent and starts no process. Live Plugin
dispatch starts the Task after commit. Plugin loss removes active work but keeps
the Agent's running state.

## Limits

Active Tasks are not durable. Use `13_13_pending_job_recovery` when the
application must choose an explicit retry after loss.

Previous: [Turn Control](../06_06_turn_control/README.md) |
Next: [Runtime Inspection](../06_08_runtime_inspection/README.md)
