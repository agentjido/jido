# Offline AI benchmarks

The ReAct benchmark family measures four workloads.

- `test/perf/jido_ai/react_memory.exs` owns live VM memory, allocator deltas, and
  retained Agent and Session size for one request with several tool rounds.
- `test/perf/jido_ai/react_state_growth.exs` owns retained Session and Thread growth
  across several sequential requests on one Agent.
- `test/perf/jido_ai/react_fresh_workflow.exs` owns fresh preflight compile cost,
  workflow shape, and retained size for independent new Agents.
- [Durable conversations](#durable-conversations) measures the end-to-end
  cost of a caller-owned Session with a persistent archive.

All runners use deterministic local inference. They need no key or network.
The conversation benchmark checks growth after the history window fills.
All runners report timing without a portable latency threshold.

Run the bounded ReAct memory profile and write its common JSON result:

```console
JIDO_MEMORY_BENCH_PROFILE=quick JIDO_MEMORY_BENCH_OUTPUT=json JIDO_MEMORY_BENCH_FILE=tmp/perf/jido_ai/react-memory-quick.json mix bench
```

Run the smoke checks with:

```console
mix test.bench test/perf/jido_ai
```

The tests validate completed model and tool work before they accept any metric.
They also run both manual scripts with two requests and validate their JSON
reports. Timing and memory values are recorded, not used as pass thresholds.

The memory quick test requires a completed request with two model calls, one
tool round, and one tool call. Manual memory profiles retain failed cases as
diagnostic results. Ratios use completed cases only. Report metadata records
the resolved scenario settings, including environment overrides and repeats.
The focused execution timers stop before retained-size measurement starts.

Run the two focused runners with:

```console
mix bench.ai.state_growth --profile quick
mix bench.ai.fresh_workflow --profile quick
```

To save JSON, use a path under the ignored report directory:

```console
mix bench.ai.state_growth --profile quick --output tmp/perf/jido_ai/state-growth.json
mix bench.ai.fresh_workflow --profile quick --output tmp/perf/jido_ai/fresh-workflow.json
```

## Durable conversations

Run a two-Turn smoke check. It creates a new directory under `tmp/perf/jido_ai`.

```console
MIX_ENV=test mix run test/perf/jido_ai/react_conversation.exs --profile quick
```

For a comparison, run each command in a fresh VM. Use unused output
directories. The full-history control accepts up to 32 Turns. The bounded
profile accepts up to 1,000. Longer runs can take tens of minutes.

```sh
export MIX_ENV=test HEX_OFFLINE=1 ERL_FLAGS='+S 4:4 +SDcpu 2 +SDio 1'
for load in simple tools; do
  mix run test/perf/jido_ai/react_conversation.exs full "$load" 16 "tmp/perf/full-$load"
  mix run test/perf/jido_ai/react_conversation.exs bounded "$load" 1000 "tmp/perf/bounded-$load"
done
```

To exercise both guards, run the same bounded workload with `guarded`.
Each Turn requests six calls. The call guard skips the first call in round
one. The result guard withholds the first 2 KiB result in round two. The
runner verifies the call IDs, both decisions, four successes and zero retries.
Compare growth within each workload. The guarded run stores less output.

```sh
MIX_ENV=test HEX_OFFLINE=1 ERL_FLAGS='+S 4:4 +SDcpu 2 +SDio 1' mix run test/perf/jido_ai/react_conversation.exs bounded guarded 256 tmp/perf/bounded-guarded
```

Each run uses one durable address, the File adapter and a local DETS
transcript. A simple Turn makes one model call. A tool Turn makes four
model calls and runs three pairs of tools. Each result contains 2 KiB
of text. Both modes use 64 messages and 200,000 projected bytes.
The bounded mode also limits the input Session to 524,288 JSON bytes.

The timed interval starts before reading history. It includes the reservation,
Flow, result lookup, transcript sync, acknowledgement and reactivation.
Logical writes count successful store put and compare-and-swap value bytes,
plus the external term sizes of the archive row and reservation. They exclude
file system metadata, deletes and physical write amplification. History reads
count indexed transcript rows during admission. Reductions cover the VM.
Every 16 Turns and at Turn 1,000 the runner collects garbage across processes
before sampling VM memory. Compare those samples separately.

The reference reads archived rows by number outside the timer. It uses all
previous Turns through Turn 16. Later it reads 32 simple Turns or six
tool Turns, enough to cover the 64-message limit for these fixtures. It
compares every model call, including instructions, tool data and source
identity. Only the local Thread sequence number can change. The runner
checks each committed result, Agent revision and exact Turn 1 recall.

### Read the report

`run.json` identifies the workload. `turns.jsonl` has one row per validated
Turn. `report.json` contains the common result and growth checks. The run
also retains `transcript.dets` and the Agent store for local inspection.
The complete archive contains model and tool content. Use synthetic data.

For each metric the exponent is
`log(total_b / total_a) / log(b / a)`. Compare consecutive prefixes of
8, 16, 32, 64, 128, 256, 512 and 1,000 Turns when available. Include the
last partial interval when its size ratio exceeds 1.5. The report shows
both the raw curve and the curve after the first 32 simple or five tool
Turns. A bounded run fails if any measured post-fill exponent exceeds
1.1 for reductions or logical writes. A short run without a comparison
reports `insufficient_data`.

Run the separate fresh-VM tests with
`mix test.bench test/perf/jido_ai/react_conversation_test.exs`. They halt
a child VM after commit, after the archive sync, after acknowledgement and after a
reviewed request commits in a successor Turn.
Each new VM must recover exactly one tool attempt and continue the conversation.
