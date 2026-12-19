# Local Flow and Durable benchmark

Use this suite to select a [checkpoint layout](../../../guides/storage/ecto-persistence.md)
and to see which effects can repeat. The workload follows the
[Restate benchmark](https://github.com/restatedev/durable-execution-benchmark/blob/33562bede4b87316611bc4f825ac9ac840c342bfcf5d66c4929d869f3dd1b8f9/WORKLOAD.md)
for the shape of W1a and W1b and the use of scheduled arrivals. This test
uses one machine and one database. It cannot establish performance across
availability zones or support a ranking against the published AWS results.

## Run from the Jido package root

```sh
mix test.bench test/perf/jido_durable
MIX_ENV=test mix run test/perf/jido_durable/run.exs --profile quick
```

The default uses immediate execution and metered ETS. The required
`mix test.bench` checks the results and the measurement logic. It has no
latency limit and needs no external service. ETS cannot recover after VM loss.

For PostgreSQL, use a local Docker engine with the same image as the
[PostgreSQL service tests](../../external/README.md). Download the image
once if it is absent.

```sh
docker pull postgres:17-alpine
MIX_ENV=test mix run test/perf/jido_durable/run.exs --profile quick --postgres --recovery
mix test.services test/external/postgres/durable_benchmark_test.exs
```

`--postgres` adds separate, packed and native Ecto layouts in one temporary
container with a random
localhost port, a new password and eight connections. The runner accepts no
database URL. It runs the version 3 migration. Each layout has its own
namespace and uses the default Term codec. The runner removes the container on normal
return or an Elixir exception. If you terminate the host forcefully, check
for the container with the `jido.service-test=true` label. The service tests
share that label.

`--recovery` requires `--postgres`. It starts isolated child VMs and halts
only the fault injection children. Keep PostgreSQL running. A recovery
sample includes the first Signal and result read in a fresh application VM.
It excludes VM boot, database connection setup and catalog discovery.

## Choose a profile

| Profile | Sequential samples per case | Scheduled 10-step load | PostgreSQL rate search |
| --- | ---: | --- | --- |
| quick | 3 | None | None |
| standard | 30 | 10 s at 5/s per mode | 5 s probes, three 10 s confirmations |
| stress | 100 | 60 s at 5/s per mode | 20 s probes, three 600 s confirmations |

```sh
MIX_ENV=test mix run test/perf/jido_durable/run.exs --profile standard --postgres
MIX_ENV=test mix run test/perf/jido_durable/run.exs --profile stress --postgres --recovery --output tmp/perf/durable-stress.json
```

Use standard to check the setup. Stress requires PostgreSQL. Allow more than
two hours, free disk space for retained workflows and WAL, and a quiet host.
A failed confirmation adds time. Do not run two benchmarks at the same time.
The runner clears only the disposable persistence tables between rate trials,
after the instance stops. It retains each execution until that trial ends.

## What the cases check

- `chain/3` and `chain/10` pass a 128-byte value between dependent Actions.
  Each Action adds its index to the first 64 bits. A closed-form sum checks
  the result for that request. The runner checks that each Action ran once.
  The clock includes input creation, execution and, for Durable, the committed
  result read. The [Flow cost suite](../jido_exec/README.md) times the start
  separately from result retrieval.
- `wide/8` and `map/8` use eight independent inputs, a concurrency limit of
  eight and a 5 ms delay in each Action. The probe measures overlap.
  `overlap_counts` gives the number of runs at each peak. Its
  timing includes the synthetic delay. Other cases have no such delay.
- `wait/10` saves nine steps. Signal delivery runs the last step.
  The same Signal must have no new effect. A conflicting retry must fail.
  `cold/10` repeats this check in up to five fresh VMs. Each regular
  sequential case gets one warmup. Each cold VM starts without a warmup.
- `crash/{steps,map}/{before,after}` runs three serial effects with a
  concurrency limit of one. The child halts after effect three commits
  and before its Action returns, or after the following wait is saved.
  The parent resumes the execution and verifies all items. `recovery_us`
  measures resume to the wait. An independent SQL statement records each
  attempt. A unique key on the effect table prevents duplicate commits.
  This protection belongs to the application. Use stable effect keys for
  operations that can repeat inside an unfinished component.

## Read the report

Use `tmp/perf/durable_local-PROFILE.json` or set a unique `--output` under
`tmp/perf`. The rate search also appends each completed trial to
`OUTPUT.trials.jsonl`. A new run with the same path replaces the old report.
Compare `source_at_start.sha256` with `source.sha256` to detect edits
during a long run. The digest covers the package source, Mix project, lock
and performance suite. Keep the scheduler count and other host work stable.

- `latency_us` uses nearest-rank percentiles. Use the raw times for small
  samples. The sequential `flows_per_second` is the reciprocal of mean
  latency for one caller. Use scheduled trials to estimate capacity.
- `sql_calls`, `pool_wait_us` and `written_bytes` are totals. Divide by
  completed workflows in a successful trial. Logical bytes count confirmed
  payload writes, including rewrites. For byte layouts the meter counts
  `value`. For native SQL it adds the bytes in `input`, `result`, `error`,
  `events`, `value` and `recovery`. It uses compact UTF-8 JSON for maps.
  This excludes separate SQL metadata columns, indexes, WAL and physical
  I/O. The byte layouts include metadata inside their encoded values.
  SQL calls include transaction control. Pool wait is the sum of Ecto queue times. `memory_bytes` is a BEAM
  snapshot after the case. It excludes the database.
- A fresh `packed/chain/10` with the default Term codec uses 28 SQL calls.
  Each of the 26 inserts checks stored data in the same statement. Two
  standalone reads each return all 26 rows. The first verifies the status
  at the end of `start/4`. The second supplies the result to `result/2`.
  A repeated ID, a retry or a wait can require more calls.
- Each load row in `raw` contains the request ID, scheduled time, generator
  send time, client dispatch time, finish time and outcome. Times are in
  microseconds relative to the trial start. A separate BEAM process sends
  seeded Poisson arrivals. The client allows 64 active calls and 4,096 total
  pending requests. A client drop has a null dispatch time. The generator
  shares schedulers with Jido. Its p99 send lag must stay within 100 ms.
- End-to-end latency starts at the scheduled time. `backlog` gives the
  number of scheduled requests without a response at each second boundary.
  This includes the client queue. `flows_per_second` includes final drain
  time. Check `failed_ids`, `outcomes` and `reconciled` before using a rate.
  After drain the runner reads stored results for failed Durable calls.
- Each layout starts at 4/s, doubles up to 128/s, then uses integer bisection
  on the first failing interval. A candidate must pass three independent
  schedules. On failure the runner decreases the rate by one and restarts
  confirmation. A pass requires successful requests, a generator that kept
  up, p99 at most 1 s and no sustained backlog growth. The last third's
  mean backlog may exceed the first third's by at most one request or 10%
  of a second of arrivals, whichever is larger. These are local search rules.
  A rate at the search ceiling is a lower bound.
- The overload trial runs at 30%, 150% and 30% of the confirmed rate for
  3/6/9 s in standard or 30/60/90 s in stress. `drain_us` measures how
  long after the rate falls the last request from the first two phases
  finishes. In a steady trial it measures the final drain. A failed
  latency target during overload is an observation. Failed requests and
  a missing confirmed rate cause a nonzero exit after report generation.

Compare layouts at the same offered rate first. Check sustained throughput
and cold recovery. A new worker must read the full packed row history.
Use separate records or native SQL tables if a checkpoint can exceed the
1 MiB packed limit. Native reads the checkpoint history and fact digests,
then fetches the values needed for replay. It lets operators query progress
and waits in SQL. These measurements apply only to direct Durable executions
and the tested history length.
