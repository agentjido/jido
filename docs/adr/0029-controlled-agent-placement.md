# ADR 0029 Placement for durable Agents

- Status: Proposed
- Date: 2026-12-12
- Last reviewed: 2026-12-13

## Context

A fixed home moves every Agent in the namespace together. Applications
also need to move a subset without restarting their other workers.
A partition can give peers different views of the connected nodes.

## Decision

Keep `jido_cluster` as an optional manager. Port its rendezvous ranking
to `Jido.Instance.Mesh` in core. Use the namespace and the pair of partition
and ID as the placement inputs. Each node uses the existing local registry.
A single application-supervised authority holds the catalogue and an explicit
membership version. It owns the Store and serializes ownership checks and
writes. Every participant uses the same authority PID for its lifetime.
This avoids a dependency from core to the manager.

A planned change freezes admission and writes only for displaced Addresses. An active
request blocks a move. Check new participants and confirm each old activation
has stopped before publishing the next version. For a waiting Turn, compare
its saved ID and persistence revision first. A failed change can leave a
worker stopped. Its old owner restores it on demand. Confirm the version after
an uncertain reply. Never replay an uncertain Signal automatically.

## Consequences

This profile supports planned moves with durable Agent records,
execution records and Signal waits. It leaves fixed-home routing available.
Only the authority can access the underlying Store. Do not use another writer
or share the namespace with a fixed-home deployment. The authority is a
throughput limit and a single point of failure. Its removal requires an
offline restart of all participants. Operators must persist the membership
and catalogue outside the authority. The Store retains the Agent data.

Use this experimental profile with trusted peers and the Term codec. Use
the fixed-home profile for deadlines. The mesh rejects wake writes and
asynchronous casts. It does not guarantee exactly-once external effects,
automatic replacement of the authority or protection against two independently
started authorities. A partition can leave two live workers. Only the worker
on the current owner can commit. Reconcile a lost reply by retained Turn ID.

## References

- [Fixed home](0020-fixed-home-instance-clustering.md)
- [Operations and recovery](../guides/fixed-home-clustering.md#place-individual-agents-on-different-nodes)
- [Distributed Waterpark](../../examples/26_distributed_agents/26_09_distributed_waterpark/README.md)
- [Jido Cluster topology](https://github.com/agentjido/jido_cluster/blob/ecef1c2/lib/jido_cluster/topology.ex)
