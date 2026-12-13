# 26_09 Distributed Waterpark

Keep each guest's visit count when a gate joins or leaves.
One Jido instance runs on each BEAM node. All guests share one namespace.

[Bryan Hunter's Waterpark talk](https://www.youtube.com/watch?v=hdBm4K-vvt0)
describes distributed actors at HCA Healthcare. This example uses a fictional
park to test one idea from the talk. A guest keeps one identity as work moves
between machines.

## What you will learn

- Send a Signal from any gate with `Jido.call/4`.
- Change the owner of some Addresses while the other workers stay up.
- Refuse a planned move while a Turn runs or the old owner cannot confirm a stop.

## Read the code

Read the [guest and authority definition](example.ex) and the
[four scenarios](example_test.exs). The [peer controls](../support/peer_hosts.exs)
connect the nodes. The [Mnesia setup](../support/mnesia_hosts.exs) puts one
disk table on A. The [approval desk](../support/approval_desk.ex) waits for a
Signal. The [test gate](../support/turn_start_gate.ex) holds an admitted visit.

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

## Limits

This experiment uses one authority and one disk. Killing A stops progress
even when B still has a worker. Storage replication, automatic replacement
of the authority and timer migration remain outside this profile.
Use a dedicated store. Stop all participants before replacing the authority.
The catalogue and membership configuration must be available at restart.
The test measures correctness, not capacity.

## Core Fit and Gaps

Core owns Address placement, admission, checkpoint access, controlled
shutdown and removal of stopped owners. The application
owns provisioning, planned membership changes and recovery
of the authority. A separate manager can map string keys to this API.
A replicated authority and transfer of scheduled wakes require
separate work. See [ADR 0029](../../../docs/adr/0029-controlled-agent-placement.md).

[Previous](../26_08_agent_round_trip/README.md)
