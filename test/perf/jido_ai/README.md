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

## Runic ReAct memory benchmark

[`react_memory.exs`](react_memory.exs) is one self-contained
reproduction and benchmark for the canonical graph-first ReAct path. It does
not call a model provider. A deterministic local inference client emits known
tool calls. A local Action returns an empty payload.

The default `quick` profile is one bounded iterative case for local checks. The
`base` profile is the shared comparison case for Jido and Runic work. It removes
model, network, payload, concurrency, and AgentServer effects. It compares two
orchestration strategies.

The benchmark-local `recursive` strategy preserves the former core path:

```text
Jido Agent.cmd/3
  -> Jido.Exec
  -> Runic.Workflow.execute/3
  -> dynamic ReAct invoke graphs
```

The production `iterative` strategy is now `Jido.AI.Reasoning.ReAct` and uses
this path:

```text
Jido Agent.cmd/3
  -> one fixed Jido iterate graph
  -> one ReAct transition Action per model round
  -> the same loop nodes for the next round
```

The base profile has these fixed defaults:

| Setting | Value |
| --- | --- |
| Strategies | `recursive` and `iterative` |
| Execution | Direct, in-memory Runic workflow |
| Tool calls | One serial call per ReAct round |
| Tool result payload | 0 bytes |
| Maximum concurrency | 1 |
| Round counts | 1, 3, and 5 |
| Isolation | One new BEAM VM for each round count |

With [Runic `0.1.0-alpha.14`](https://hex.pm/packages/runic/0.1.0-alpha.14),
both strategies completed all three cases. Each case made one tool call
per round and one more model call than the number of rounds.

One local run with four schedulers, Elixir 1.20.5 and OTP 29 measured these
peak increases in process memory above the baseline after garbage collection.

| Rounds | Recursive | Iterative | Iterative / recursive |
| ---: | ---: | ---: | ---: |
| 1 | 5.76 MiB | 4.37 MiB | 0.76x |
| 3 | 8.24 MiB | 4.89 MiB | 0.59x |
| 5 | 13.83 MiB | 4.92 MiB | 0.36x |

### What the comparison measures

The recursive strategy adds a new ModelRound and tool Flow to the active
Runic workflow on each round. The iterative strategy uses a fixed loop.
Its peak process memory grew less in this run. Results vary by host.

Each case starts a new request in a fresh VM. To measure the cost of
retaining history across requests, use the
sequential state-growth runner, `react_state_growth.exs`, described above.

The core implementation preserves the normal request and response contract,
parallel tools, durable review waits, model and tool counts, Session entries,
output guards, retry routing, and budget routing.

One loop transition calls the existing ReAct Actions inside one outer Runic
Action. Each tool batch runs as a short-lived Runic Flow with explicit parallel
tool nodes. The inner Flow is discarded after the round, so it cannot expand
the active outer graph. An approved review resumes through another fixed loop.

The remaining boundary is checkpoint detail. Inner model work and a complete
tool batch belong to the outer transition checkpoint. They do not have separate
checkpoints in the active outer workflow.

The benchmark keeps the former recursive Flow in the benchmark file only. It is
not a second library implementation.

### Run and capture the base case

Run the base profile in the production Mix environment:

```sh
JIDO_MEMORY_BENCH_PROFILE=base mix bench
```

Save one report that you can attach to an issue or send to another developer:

```sh
JIDO_MEMORY_BENCH_PROFILE=base mix bench 2>&1 | tee runic-react-memory.txt
```

The report records the Jido Git revision, dirty-worktree state, Runic version,
Elixir version, OTP version, system architecture, scheduler count, and memory
sample interval. For each isolated case, it reports:

- elapsed time;
- peak process, total, binary, and ETS memory above the forced-GC baseline;
- final process-memory change;
- retained Agent and Session term sizes;
- committed Thread entry count;
- model, tool-round, and tool-call count checks; and
- the Runic error and stack trace when a case fails.

The report also shows the compiled Runic graph component count, build-log entry
count, shared size, and flat size. It compares the peak process memory of the
three-round and five-round cases with the one-round case.

The script records errors in the report. Check the outcome of each case
before comparing memory use. `mix test.bench` requires both strategies to
complete the base cases with the expected model and tool call counts.
Memory values are diagnostic measurements.

### Run the expanded profile

The expanded profile keeps the same deterministic model and tool. It adds the
managed AgentServer path, four-call workloads, parallel execution, and a small
tool payload:

```sh
JIDO_MEMORY_BENCH_PROFILE=expanded mix bench
```

This profile runs 18 recursive-strategy isolated cases:

- direct and managed execution;
- 1, 3, and 4 rounds; and
- serial, constrained, and parallel workloads.

The workloads are:

| Workload | Tool calls per round | Maximum concurrency |
| --- | ---: | ---: |
| `serial` | 1 | 1 |
| `constrained` | 4 | 1 |
| `parallel` | 4 | 4 |

### Configuration

| Environment variable | Meaning |
| --- | --- |
| `JIDO_MEMORY_BENCH_PROFILE` | `quick`, `base`, or `expanded` |
| `JIDO_MEMORY_BENCH_STRATEGIES` | Comma-separated `recursive` or `iterative` strategies |
| `JIDO_MEMORY_BENCH_MODES` | Comma-separated `direct` or `managed` modes |
| `JIDO_MEMORY_BENCH_ROUNDS` | Comma-separated round counts from 1 through 8 |
| `JIDO_MEMORY_BENCH_WORKLOADS` | Comma-separated workload names |
| `JIDO_MEMORY_BENCH_PAYLOAD_BYTES` | Bytes returned by each tool call, from 0 through 1,000,000 |
| `JIDO_MEMORY_BENCH_REPEATS` | Number of isolated runs for each case |
| `JIDO_MEMORY_BENCH_SAMPLE_MS` | VM memory sampling interval |
| `JIDO_MEMORY_BENCH_OUTPUT` | `markdown` or `json` |
| `JIDO_MEMORY_BENCH_FILE` | Path for the report, such as `tmp/perf/jido_ai/react-memory-quick.json` |

Peak values come from `:erlang.memory/0`. Retained values come from
`:erts_debug.size/1` and `:erts_debug.flat_size/1`. These are VM-level
diagnostics, not operating-system resident-set measurements. Use the same
Elixir, OTP, Runic version, scheduler count, Mix environment, and host when you
compare two commits.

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
