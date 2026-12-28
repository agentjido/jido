# Jido V3 Consolidation

> [!WARNING]
> The `main` branch contains Jido V3 beta development. APIs can change during
> the beta period. Use the `v2.x` branch for Jido V2 maintenance.

This branch consolidates the four core Jido repositories, `jido`,
`jido_action`, `jido_signal`, and `jido_ai`, into one Mix project and one OTP
application. The first source port is complete. The project is now testing and
refining the module boundaries that became visible after the packages moved
together.

Release-readiness work includes:

- final review of user and module documentation;
- final review of tutorials and examples;
- migration guidance from the four separate packages;
- a complete public API and compatibility review; and
- final performance baselines across the supported runtime matrix.

The main work is:

- organize code by `Jido.*` ownership instead of old package boundaries;
- keep one `Jido.Application` composition root;
- use `Jido.Flow` as the Agent behavior boundary;
- compile Actions and Flows to Runic workflows; and
- keep `Jido.Joi` schemas as the Jido data boundary.

The repository keeps its architecture and consolidation decisions in
[`docs/architecture/module-dependency-map.md`](docs/architecture/module-dependency-map.md).

Use the [documentation index](docs/README.md) for project documents, required
fixed paths, and material that still needs review.

## Install the beta

Add this dependency to try the consolidated Jido package:

```elixir
{:jido, "== 3.0.0-beta.3"}
```

See the [beta.3 release notes](https://github.com/agentjido/jido/releases/tag/v3.0.0-beta.3)
and the [v2-to-v3 migration guide](https://github.com/agentjido/jido/blob/v3.0.0-beta.3/guides/reference/v2-to-v3-migration.md).

Use the Git dependency to test the current development branch:

```elixir
{:jido, github: "agentjido/jido", branch: "main"}
```

## Versions and support

Jido V3 ships as 3.0 prereleases from `main`. Jido 2.x is maintained on the
`v2.x` branch and stays supported after 3.0.0 ships. Both lines receive
security fixes. To report a vulnerability privately, follow the
[security policy](https://github.com/agentjido/jido/blob/main/SECURITY.md).

## Local checks

```sh
mix deps.get
mix test                 # Fast local tests
mix test.slow            # Release builds, leases and recovery
mix test test            # All unit tests
mix test.ci
mix test.all
mix test.contracts
mix test.authoring
mix test.examples        # Fast local examples
mix test.examples.slow   # Peer, fleet, swarm and long-running examples
mix test.examples.all    # All examples
mix test.property
mix test.fuzz
mix test.load
mix test.peer
mix test.bench
mix quality
mix reach.check --arch --smells
```

Live provider and external service checks are separate opt-in commands.

`mix quality` blocks highest-priority Credo findings, compile warnings,
Dialyzer errors, ExDNA errors, Reach architecture errors, and formatting
errors. It also prints the full strict Credo backlog as advisory output.
Dialyzer checks new warnings against the line-specific baseline in
`.dialyzer_ignore.exs` and rejects unused baseline entries.
ExDNA reports all clone groups and fails above the current 17-clone baseline.

Run external services and the paid provider only when you explicitly select
them:

```sh
mix test.services
JIDO_LIVE_OPENAI_API_KEY=... mix test.live
```

The live command requires a dedicated test key. See `test/external/README.md`
and `test/external/jido_ai/README.md` for setup and cleanup rules. The CI
workflow runs each required offline surface as a named job. Its
scheduled or manual extended jobs run longer fuzz, load burn-in, and benchmark
checks. Service and live jobs are manual only.

To build your first Agent, follow
[Getting Started](guides/start-here/getting-started.livemd) and
[Build Your First Agent](guides/start-here/first-agent.livemd). Then browse the
[example catalog](examples/README.md) or run the
[offline ReAct tool loop](examples/17_ai_reasoning_flows/17_01_react_tool_loop/README.md).

## Runic ReAct memory benchmark

[`test/perf/jido_ai/react_memory.exs`](test/perf/jido_ai/react_memory.exs) is one self-contained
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
[sequential ReAct benchmark](test/perf/jido_ai/README.md).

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

Peak values come from `:erlang.memory/0`. Retained values come from
`:erts_debug.size/1` and `:erts_debug.flat_size/1`. These are VM-level
diagnostics, not operating-system resident-set measurements. Use the same
Elixir, OTP, Runic version, scheduler count, Mix environment, and host when you
compare two commits.

