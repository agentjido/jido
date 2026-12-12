# Action and Flow load verification

Run `mix test.load test/perf/jido_exec` from the package root. The suite runs 200 fixed one-step workflows with
bounded concurrency. It verifies that each result keeps its own ID and input, every caller task stops, every supervised
execution task stops, and the shared execution supervisor returns to its starting child set.

Elapsed time is not a pass condition. Use the burn-in command for repeated fresh BEAM runs:

```sh
sh test/perf/jido_exec/burn_in.sh 10
```

## Flow cost comparison

Run this from the Jido package root in a separate VM. No external services
are required.

```sh
MIX_ENV=test mix run test/perf/jido_exec/flow_cost.exs --profile quick
MIX_ENV=test mix run test/perf/jido_exec/flow_cost.exs --profile standard
MIX_ENV=test mix run test/perf/jido_exec/flow_cost.exs --profile stress
```

Read `tmp/perf/flow_cost-<profile>.json`. Use `--output tmp/perf/NAME.json`
to keep another run. The runner checks each case before warmup and after
each sample. It records case errors, continues to the next case and exits
with a nonzero status after writing the report if a case failed.

| Profile | Steps or completed prefix | Samples after one warmup |
| --- | --- | --- |
| quick | 4, 8, 16 | 2 |
| standard | 16, 32, 64 | 3 |
| stress | 16, 32, 64, 128, 256 | 3 |

For a comparison with [Runic PR 56](https://github.com/zblanco/runic/pull/56),
use a disposable Jido checkout with the Runic branch in a sibling directory
named `runic`. Run the standard profile with the locked dependency first.
Use a separate output name for each run. In the disposable checkout only,
replace the Runic entry in `mix.exs` with `{:runic, path: "../runic"}`
and rebuild both packages. This refreshes the types that depend on Runic
structs.

```sh
MIX_ENV=test mix deps.compile runic --force
MIX_ENV=test mix compile --force --warnings-as-errors
```

Repeat the standard profile, then use stress to check the four doublings.
Verify the
`runic_prepare_one` field in both reports. The version string alone can be
the same in both builds. The `runic_build` field hashes the compiled Workflow,
Execution, Join and Worker modules. Keep the package dependency on the
released version.

To enforce the growth limit, use the Runic build with single-activation
preparation and run this command.

```sh
MIX_ENV=test mix run test/perf/jido_exec/flow_cost.exs --profile stress --check-growth
```

The command checks the median reduction counts for all 16 doublings.
A missing measurement or an exponent above 1.1 fails the check. The report
lists each failing pair under `growth_check.violations`. Without the flag,
the report still lists violations for the selected sizes. The command
rejects the flag on other profiles or when Runic lacks `prepare_one/1`.
The benchmark test in CI skips this stress check only on the original
Runic 0.1.0-alpha.13 without that function. After the Runic release,
raise the minimum dependency, refresh the lockfile and remove the skip.

The chain adds each step number to the preceding result. The wide Flow
reads the same input on each branch and returns every result. Compare
the following cases at the same size.

| Case | Timed operation | Check outside the clock |
| --- | --- | --- |
| `build` | Normalize a definition and compile it to Runic | Each named component exists |
| `exec` | Run a normalized Flow with `Jido.Exec.run` | Exact result and one visit per Action |
| `durable` | Start a fresh execution with `Jido.Durable.start` through completion | Read the committed result and check visits |
| `resume` | Deliver a Signal to a saved wait with `Jido.Durable.signal` and run one final Action | Check the result and confirm that no earlier Action ran again |

Public run calls include their own compilation. Do not add the build time.
The resume setup runs the entire prefix before measurement. Its last Action
uses only the original scalar input. A longer prefix also makes the graph
larger. Use `resume/inactive` to hold the graph fixed and vary only the
unused earlier binary from 1 KiB to 64 KiB to 4 MiB.

Every profile checks two 50,100-integer results with one selected output
and both effects, then a 17 MiB binary. Both immediate and durable runs
must return the exact data. The batch runs the same 16 two-step Flows with
1, 4 and 8 concurrent callers. It checks each caller's result. Each case
waits for the execution task supervisor to return to its initial child set.

### Read the measurements

- Compare `median.system_reductions` and `median.elapsed_us` first. Reductions
  cover the entire VM. Keep the machine and scheduler count the same.
  Use the raw samples to check variation. These small runs do not measure
  tail latency.
- Each `growth` entry compares adjacent sizes. Each `span` entry compares
  the first and last sizes. For `exec` and `durable`, aim for a reductions
  exponent of at most 1.1 over the stress range. Check each doubling too.
  Use `--check-growth` to enforce the target. `runic_prepare_one` shows
  whether the installed Runic has the single-activation helper.
  The exponent is
  `log(cost2 / cost1) / log(size2 / size1)`. A value near 1 indicates
  proportional growth over that interval. `delta_per_added_step` divides
  the change in total cost by the added steps. For resume this measures the
  cost of more completed history with one remaining Action.
- For serial runs, `indicators.late_to_early` compares reductions between
  Action entries over the last and first quarter of the chain. A value
  near 1 indicates stable cost. `before_first_*` covers work before the
  first Action. `from_last_*` includes the last Action and completion.
  The markers sit just outside the timer. They include scheduling and
  measurement overhead.
- The ETS adapter counts successful value reads and writes in bytes.
  `fact_index_bytes` counts writes to keys ending in `:facts:index`.
  `stored_bytes` measures the final value bytes above the empty instance
  baseline, including the saved prefix. Resume resets the traffic counters
  after the wait. Result verification adds no traffic to the reported cost.
  These figures exclude keys, VM heap overhead and physical disk I/O.
- Check `indicators.written_per_payload_byte` for the binary case and
  `indicators.flows_per_second` for the batch. Compare the same profile,
  Jido source digest and Runic version when repeating a measurement.
  The 30-second operation deadline limits stalled work. There is no
  timing target for passing a benchmark.

### Check storage and recovery

```sh
mix test test/jido/durable/packed_checkpoint_test.exs
mix test test/jido/agent_server/durable_turn/checkpoint_store_test.exs
mix test.bench test/perf/jido_exec/runner_test.exs
```

The SQLite test counts rows returned by queries for chains of 8, 16 and
32 Actions. It checks that a running Worker does not read the full prefix
at every checkpoint. It also checks the result, a restart, a missing row
and the size limit. The ETS benchmark uses the default separate layout.
Its tests allow up to 64 KiB of extra reads when inactive data grows from
1 KiB to 4 MiB. The 17 MiB result must write less than 1.1 times its size.
This byte ratio is separate from the exponent for BEAM reductions.
