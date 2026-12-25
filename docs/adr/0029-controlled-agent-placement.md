# ADR 0029 Placement and member failover for durable Agents

- Status: Accepted
- Date: 2026-12-12
- Last reviewed: 2026-12-25

## Context

A fixed home moves every Agent in the namespace together. Applications
also need to move a subset without restarting their other workers.
A partition can give peers different views of the connected nodes.

## Decision

Port the Jido Cluster rendezvous ranking to `Jido.Instance.Mesh` in core.
Use the namespace and the pair of partition and ID as the placement inputs. Each node uses the existing local registry.
A single application-supervised authority holds the catalogue and an explicit
membership version. It owns the Store and serializes ownership checks and
writes. Every participant uses the same authority PID for its lifetime.

A planned change freezes admission and writes only for displaced Addresses. An active
request blocks a move. Check new participants and confirm each old activation
has stopped before publishing the next version. For a waiting Turn, compare
its saved ID and persistence revision first. A failed change can leave a
worker stopped. Its old owner restores it on demand. Confirm the version after
an uncertain reply. Never replay an uncertain Signal automatically.

### Automatic member failover

Keep planned changes as the default. With `failover: :automatic`, the
authority subscribes to [OTP node events](https://www.erlang.org/docs/25/man/net_kernel.html#monitor_nodes-2)
before checking the initial connections. It treats a disconnect as loss of
the grant. It does not need to prove that the remote process has died.

On loss of a member the authority cancels any pending membership change,
removes that node and increments the topology version. Only Addresses
from the lost member get new owners and epochs. The same process handles
each Store operation and publishes the new grants. A write that reached
the Store before the change can commit. A later write from the former owner
fails even if the record has the same revision. Survivors restore the saved
Agent on demand. If no owner remains, reject calls until a new member joins.

Treat the node name as revoked for the authority's lifetime. The Store
gateway identifies callers by node. Reusing a revoked name could authorize
a surviving worker with stale state. A reconnected node can still route
requests. Start replacement owners under fresh names. A connection alone
never adds a member. With the opt-in `rebalance` option, the authority adds
only a listed candidate that runs the instance, through the same
drain-before-publish change as a planned move, and never a revoked name
([ADR 0041](0041-cluster-capabilities-on-the-mesh-authority.md)).

### Keyed manager in core

Core also owns the string-key API from the experimental Jido Cluster v3
profile, as `Jido.Cluster.InstanceManager` and `Jido.Cluster.Topology`
([#691](https://github.com/agentjido/jido/issues/691)). The manager maps each key
to the Address with its namespace and the key as the ID. It starts the Mesh
authority as a temporary child and adds no placement, admission or Store
logic. Its names, child specification, return values and errors match the
standalone profile, so a consumer removes `:jido_cluster` instead of renaming
calls. Core keeps no dependency on the standalone package. That package keeps
the v2 runtime: the `:soft_owner` partition policy and per-key Bedrock leases.

## Consequences

This profile supports planned moves and member failover with durable Agent records,
execution records and Signal waits. It leaves fixed-home routing available.
Only the authority can access the underlying Store. Do not use another writer
or share the namespace with a fixed-home deployment. The authority is a
throughput limit and a single point of failure. Its removal requires an
offline restart of all participants. Operators must persist the membership
and catalogue outside the authority. The Store retains the Agent data.

Use this experimental profile with trusted peers and the Term codec. Use
the fixed-home profile for deadlines. The mesh rejects wake writes. A cast
holds its admission on the owner until its Turn settles
([ADR 0041](0041-cluster-capabilities-on-the-mesh-authority.md)). It does not guarantee exactly-once external effects or
automatic replacement of the authority. Two independently started
authorities on one Store and namespace are refused only when the manager sets
`authority_lease`; without it, operators must prevent them. A partition can leave two live workers. Only the worker
on the current owner can commit. Reconcile a lost reply by retained Turn ID.

## References

- [Fixed home](0020-fixed-home-instance-clustering.md)
- [Cluster capabilities on the Mesh authority](0041-cluster-capabilities-on-the-mesh-authority.md)
- [Operations and recovery](../guides/fixed-home-clustering.md#place-individual-agents-on-different-nodes)
- [Distributed Waterpark](../../examples/26_distributed_agents/26_09_distributed_waterpark/README.md)
- [Jido Cluster topology](https://github.com/agentjido/jido_cluster/blob/ecef1c2/lib/jido_cluster/topology.ex)
- [Standalone v3 profile](https://github.com/agentjido/jido_cluster/tree/c942541b2af95135c481da9733ec741e35a0168d/v3)
- [Keyed manager migration](../guides/fixed-home-clustering.md#migrate-from-the-standalone-v3-profile)
