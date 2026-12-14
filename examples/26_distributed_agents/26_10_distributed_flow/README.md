# 26_10 Distributed Flow

Run one Jido Flow across three BEAM nodes. If a worker dies, repeat its
addition once on the other worker. The coordinator still returns 34.

## What you will learn

- Place individual steps of a compiled Flow on different nodes.
- Keep a completed branch when its sibling loses a reply.
- Stop with an uncertain outcome when the retry limit is reached.

## Read the code

Start with the [Flow and placement rules](example.ex). The
[remote executor](remote_executor.ex) sends work to a supervised Task.
The [tests](example_test.exs) use an [Action telemetry handler](support/attempts.ex)
to pause a specific attempt and record where each Action ran. The
[peer controls](../support/peer_hosts.exs) load the same code on each node
and can kill a test BEAM.

Follow the first test from A to B and C. The left branch returns 12 from B. The
right branch returns 22 from C. A joins them to make 34. Compare that sequence
with the recorded starts after a branch fails.

## Run it

From the Jido repository root, run

```sh
mix test.examples examples/26_distributed_agents/26_10_distributed_flow --warnings-as-errors
```

The tests start isolated local peers. A starts with 1 and adds 1.
B and C both receive 2. A joins their results.

| Step | Normal run | Loss of B | Result |
| --- | --- | --- | ---: |
| `first` | A | A | 2 |
| `left` | B | B, then C | 12 |
| `right` | C | C | 22 |
| `join` | A | A | 34 |

## Important behavior

The control sets `retry_on_loss: false`. Once C finishes its addition, the
test kills B's Task while its Action is paused. The caller receives a
`Jido.Error.ExecutionError` with `outcome: :uncertain`. The join never runs.

With recovery enabled, the executor keeps one Runic dispatch open for the
branch. It gives the same work to C if B's Task is killed or its connection
is lost. The tests also kill B's entire BEAM after the Action computes 12
but before it returns the result. Both cases produce one join. If C's
replacement Task also dies, the Flow stops with an uncertain outcome.

The coordinator waits up to 15 seconds for the execution. Each remote Task
gets a five-second result wait. The executor stops a timed-out Task and
does not retry a timeout or a returned Action error. After each run, the
tests check for active workflows and remote Tasks. The test harness stops
the remaining peers.

## Limits

This example sends an executable function to trusted peers with identical
code. A must survive. The example provides no persistent recovery of the
coordinator and no guarantee that work stops across a network partition.
Keep retries limited to operations that are safe to repeat. A lost reply
can hide a completed payment, message or other external effect.

## Core Fit and Gaps

`Jido.Exec.compile/2` supplies the graph. Runic tracks dependencies and
accepts one result per dispatch. `Jido.Exec.result/2` returns the Flow
result. The application selects hosts and decides which Actions can repeat.
This example uses a custom Runic executor. It does not change the default
`Jido.Exec.run/4` path or move an Agent. Worker discovery and durable
tracking of external effects need separate policies.

[Previous](../26_09_distributed_waterpark/README.md)
