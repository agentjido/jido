# 13_03 VM Recovery

A fresh BEAM restores the same AgentServer Turn from a synced DETS file.

## What you will learn

- Supply the existing `Jido.Persistence.Store` byte contract.
- Own the DETS process before Jido with an application supervisor.
- Restore step 6 after SIGKILL without repeating steps 1–5.

## Read the code

The [recovery test](vm_recovery_test.exs) starts two BEAM instances in
succession. Follow the path to `flow.dets` to see how the second instance finds
step 6. The [adapter test](dets_store_test.exs) checks storage separately.

Read [the supervisor](vm_recovery.ex), then [the adapter](support/dets_store.ex).
The Flow is shared with
[Saved Progress](../support/saved_progress_agent.ex).

```text
application supervisor (:rest_for_one)
  ├─ DETS owner
  └─ Jido instance
       ├─ shared Runic Runner
       └─ Agent activation supervisors
```

The adapter implements `get/2` and `compare_and_swap/4`. One GenServer serializes
conditional writes and calls `:dets.sync/1` before success. Agent records and native
graph checkpoints use the same adapter. AgentServer owns all execution decisions.

Each numbered step calls [Advance](../support/saved_progress_advance.ex).
It adds one. The test checks which steps ran on each BEAM so a repeated
step cannot hide behind the final total.

The [peer controls](../support/durable_peer.exs) start the two nodes. The
[barrier](../support/durable_step_probe.exs) holds the step so the test can
stop the first node at a known point.

## Run it

```sh
mix test.examples examples/13_durable_execution/13_03_vm_recovery --warnings-as-errors
```

Expected result: the writer saves steps 1–5, then dies while step 6 runs. The reader
starts the store and Jido, then calls `Jido.thaw/4` with persistence configured. Only steps
6–10 run in the reader. A completed Turn restores without another execution.

## Important behavior

The application explicitly restores a known Agent ID. No recovery scanner is
added. The tests use [barriers](../support/durable_step_probe.exs)
and [peer controls](../support/durable_peer.exs). They stop the
store and check that the DETS table closes.

## Limits

The adapter is an example for one BEAM and one local file. It is not a concurrent
BEAM writer service. The test proves BEAM loss with retained storage, not power
loss, host loss, or cluster takeover. Code must remain compatible during recovery.

Previous: [Saved Progress](../13_02_saved_progress/README.md) | Next: [Accepted Work](../13_04_accepted_work/README.md)
