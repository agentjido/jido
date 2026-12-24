# 26_09 Distributed Waterpark

Keep each guest's visit count when a gate joins, leaves or crashes.
One Jido instance runs on each BEAM node. All guests share one namespace.

[Bryan Hunter's Waterpark talk](https://www.youtube.com/watch?v=hdBm4K-vvt0)
describes distributed actors at HCA Healthcare. This example uses a fictional
park to test one idea from the talk. A guest keeps one identity as work moves
between machines.

## What you will learn

- Send a Signal from any gate with `Jido.call/4`.
- Change the owner of some Addresses while the other workers stay up.
- Refuse a planned move while a Turn runs or the old owner cannot confirm a stop.
- Recover 100 guests and resume a saved approval after a BEAM crash.
- Read a saved result when an owner dies before it can reply.
- Reject writes from an isolated worker after its node reconnects.

## Read the code

Read the [guest and authority definition](example.ex) and the
[nine scenarios](example_test.exs). The [peer controls](../support/peer_hosts.exs)
connect the nodes. The [Mnesia setup](../support/mnesia_hosts.exs) puts one
disk table on A. The [approval desk](../support/approval_desk.ex) waits for a
Signal. The [test gate](../support/turn_start_gate.ex) holds an admitted visit.
The [persistence gate](../support/persistence_gate.ex) pauses a write before
it reaches the Store.

Compare the first two tests. With a fixed home, all 300 visits go to A. With
placement by Address, look for the guests whose workers change. Check their
saved counts after the move.

## Run it

`mix test.examples examples/26_distributed_agents/26_09_distributed_waterpark --warnings-as-errors`

The control uses fixed-home routing. All 300 calls succeed, but all 100 guests
run on A. This was the first failed check when we required three owners.

The placement test starts four real local BEAM peers with the same Jido version.
The first three host the initial group. Every member sends one visit to
every guest in each phase.

| Members | Visits per guest | Total recorded visits |
| --- | ---: | ---: |
| A, B, C | 3 | 300 |
| A, B, C, D | 7 | 700 |
| A, C, D | 10 | 1,000 |

## Important behavior

Start the authority once on A. Pass `Mesh.options(mesh)` to each Jido child.
Use `Mesh.owner(mesh, address)` to select the node for initial creation.
After creation callers need only the instance name, Address and Signal.

### Planned moves

Start D's instance before adding D to the membership. Read the version with
`Mesh.topology/1`. Call `Mesh.reconfigure(mesh, version, members)` and check
its result. Only the selected workers stop. The next visit restores each
displaced guest. The test verifies the exact worker PIDs that changed, each
committed revision and the final state. It stops B only after the transfer.
Test cleanup stops the remaining peers and removes the temporary disk store.

In the default manual mode, B loses access to the authority if the link
between A and B breaks. A cannot move
B's guests. After reconnection a planned handoff succeeds. B's previous
write condition stays invalid even after the same guest returns to B.

### Automatic recovery

Connect every member to A first. Use this child specification on A.

```elixir
Waterpark.authority(instance, addresses, [node_a, node_b, node_c], store, :automatic)
```

The crash test sends 300 visits to 100 guests and saves a waiting approval
on B. It sends `SIGKILL` to B's BEAM process. No caller stops the workers or
calls `Mesh.reconfigure/3`. Before the patch, the membership still included
B after five seconds. With automatic recovery, the authority reports A and C
at version 2. The test waits up to five seconds for this observation on local
peers. It does not retry any visit.

Only B's guests change ownership. Their next calls restore committed state.
A and C each send another 100 visits. The test reads all 100 snapshots and
checks for five visits per guest. The approval resumes with its original
Turn ID. In a separate test, B dies after a commit and before its reply.
The caller uses `result_handoff: true` and `Jido.turn_result/3` to recover
that result. Replaying an uncertain call can duplicate the visit.

### Network partitions

Automatic mode treats loss of the authority's connection to B as a failure.
The test keeps B and its worker alive. After reconnection, the old worker
cannot accept work, overwrite the checkpoint or delete it. B can route a call
to A. The authority rejects B's node name as an owner for the rest of its
lifetime. Use a fresh node name for a replacement.

A separate test pauses a write on B, disconnects B and waits for A to take
over. It reconnects B and releases the pending write before A changes the
record. The caller sees an uncertain outcome. The test checks that the
saved bytes are unchanged and that A can commit the next visit.

## Limits

This experiment uses one authority and one disk. Killing A stops progress
even when B still has a worker. Storage replication, automatic replacement
of the authority and timer migration remain outside this profile.
Use a dedicated store. Stop all participants before replacing the authority.
The catalogue and membership configuration must be available at restart.
The test measures correctness, not capacity.

## Core Fit and Gaps

Core owns Address placement, admission, checkpoint access, controlled
shutdown and automatic removal of disconnected owners. The application
owns provisioning, planned membership changes and recovery
of the authority. `Jido.Cluster.InstanceManager` maps string keys to this API.
A replicated authority and transfer of scheduled wakes require
separate work. See [ADR 0029](../../../docs/adr/0029-controlled-agent-placement.md).

[Previous](../26_08_agent_round_trip/README.md) · [Next](../26_10_distributed_flow/README.md)
