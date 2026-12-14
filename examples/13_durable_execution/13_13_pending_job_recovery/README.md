# 13_13 Pending Job Recovery

An Agent saves approval and requires an explicit new attempt after runtime loss.

## What you will learn

- How request, approval, retry, and completion use separate Turns.
- How stable job and attempt IDs reject stale results after restore.

## Read the code

Follow `job-1` through the [test](pending_job_recovery_test.exs). The
[Agent](pending_job_recovery.ex) saves approval for `attempt-1`. The
[job runtime](job_runtime.ex) starts the work. A [test barrier](../../support/job_runner.exs)
holds it while the test stops the process. After restore, find
`retry_job_signal/1` and check why only `attempt-2` can finish the job.

## Run it

```sh
mix test.examples examples/13_durable_execution/13_13_pending_job_recovery --warnings-as-errors
```

Expected result: saved approval survives Agent loss, no Task appears on restore,
and an explicit retry starts a new attempt that rejects the old result.

## Important behavior

The `:running` state records an accepted attempt. It does not prove that a Task
is still alive. The caller must choose retry or cancellation after loss.

## Limits

Jido does not choose the retry policy or generate application attempt IDs. The
runtime service must be supplied again when a retry needs a non-default client.

Previous: [Durable Timed Resume](../13_12_durable_timed_resume/README.md) |
Next: [Recover a durable topology handoff](../13_14_topology_handoff/README.md)
