---
title: Route and recover a Jido namespace on two BEAM nodes
status: current
last-reviewed: 2026-12-26
---

# Route and recover a Jido namespace on two BEAM nodes

Use fixed-home clustering to let either node send Signals to a durable Agent.
One configured node owns all Agent activations and wake delivery in the
namespace. The other node can accept requests while the home starts.
Jido uses native OTP distribution and requires no additional package.

## Set up both nodes

Give each BEAM a distinct node name and use the same secret cookie. Connect the
nodes over a trusted private network. On Fly, use each Machine's stable private
hostname and enable IPv6 distribution where the deployment requires it. Include
OTP Mnesia in the host release if you use the native store profile below.
Keep the home and the store running while deadlines are pending.
[Fly private networking](https://docs.fly.io/networking/private-networking)

Use the same Jido instance name, namespace, and cluster settings on both
Machines. The deployment supplies the node atom. A client must not supply it.

```elixir
config :my_app, MyApp.Tickets,
  namespace: "support/tickets",
  persistence: {Jido.Persistence.Mnesia, table: :ticket_records, sync_writes: true},
  cluster: [home: :"tickets@a-host", generation: "deployment-1", rpc_timeout: 5_000]
```

Configure persistence at runtime for a clustered `use Jido` module. Use
`cluster: false` for the default local instance. A nonpersistent fixed home
needs only `home:` and an explicit `namespace:`.

For native recovery from A to B, put the only `disc_copies` replica of
`:ticket_records` on B. It must be a `:set` with attributes `[:key, :value]`
and `local_content: false`. B owns the schema and durable volume. A uses a
RAM-only schema and joins B with `:mnesia.change_config(:extra_db_nodes, [node_b])`.
A holds no replica of the ticket table. Check the table placement and confirm
both BEAMs see B before you start the home. The store becomes unavailable
to A when B or the link fails. Loss of B's disk requires a separate restore.
[OTP Mnesia](https://www.erlang.org/docs/27/apps/mnesia/mnesia.html)

Provision the home record offline when the namespace is new:

```elixir
profile = {Jido.Persistence.Mnesia, table: :ticket_records, sync_writes: true}
:ok = Jido.change_cluster_home(profile, "support/tickets", :not_found, {node_a, "deployment-1"})
```

Keep an existing home record on restart. A durable home must match its stored
node and generation before it can open the namespace. Availability of the
canonical store is a condition for home startup.

## Send work to one Address

Create the Agent on the home. Send work through either instance. Keep the Turn
ID in your application if you need to retrieve a terminal result after a lost
reply.

```elixir
{:ok, address} = Jido.agent_address(MyApp.Tickets, "ticket-42")
Jido.call(MyApp.Tickets, address, signal, turn_id: turn_id, result_handoff: true)
{:ok, result} = Jido.turn_result(MyApp.Tickets, address, turn_id)
# Record the result before you clear it.
:ok = Jido.acknowledge_turn_result(MyApp.Tickets, address, result.turn_id)
```

Use `Jido.status/3` for observation and `Jido.cast/3` for best-effort dispatch.
A verified unavailable endpoint returns `:cluster_unavailable`. A mutating
request that may have reached the home can return `{:cluster_outcome_unknown, reason}`.
The router makes one attempt. The home limits the wait for activation before
it sends the Signal. A transport failure can occur before or after admission.
A caller timeout leaves accepted work running. Look up or reconcile the
outcome before resending. A retained result remains readable
until you acknowledge it from either node. An absent result can mean work is still
running. A repeated Turn ID does not deduplicate submissions.

Use the home for creation, activation, lifecycle controls, writes through the
instance's persistence selector, and result acknowledgement. `Jido.submit/4`
and worker PIDs have local scope. Run managed activations under the home
instance.

## Move the home after a verified stop

Use a new generation for every move, including a return to the original node.
Jido records one permanent `jido:retired-home:v1:` key per outgoing generation
in the same store. Back up and restore these keys with the home record.
A retired generation returns `{:error, :invalid_cluster_home}`. The marker
does not stop the current home. If a move is interrupted, check the canonical
record before deciding whether to continue the move.

Upgrade all processes that change the home before relying on this check.
Older writers ignore the markers. Jido cannot reconstruct generations that
were retired before the upgrade. See the [round trip](../../examples/26_distributed_agents/26_08_agent_round_trip/README.md).

1. Quiesce the application producers. Let work that is already running settle
   if possible. Stop the old supervised instance, including its Wake and Agent
   children. A parent can restart a permanent child, so remove or disable its
   child specification. For a crash, confirm the old BEAM stopped through the
   host control plane and prevent it from restarting with the old settings.
   A distribution disconnect is insufficient evidence.
2. On B, verify the canonical store and resolve interrupted writes. Check the
   saved state and its wait or retained result through the last acknowledged
   Turn. Keep B as ingress until the old home is fenced.
3. Change the home record with the exact prior tuple and a fresh generation.
   After an uncertain write, use `Jido.check_cluster_home/3` before starting
   an instance on the new configuration. Keep B's Mnesia store running.

   ```elixir
   old_home = {node_a, "deployment-1"}
   new_home = {node_b, "deployment-2"}
   :ok = Jido.change_cluster_home(profile, "support/tickets", old_home, new_home)
   :ok = Jido.check_cluster_home(profile, "support/tickets", new_home)
   ```

4. Restart B's Jido child with B as the home. Jido reloads the wake index and
   resumes overdue work by Address. Return A as ingress with the new settings.
   If A must rejoin B's Mnesia schema, restart the RAM-only client and confirm
   the authoritative table first. Resolve any Mnesia inconsistency before
   reopening traffic. [Mnesia partition recovery](https://www.erlang.org/docs/27/apps/mnesia/mnesia_chap7.html)
5. Read the terminal result by its original Turn ID. Record it in your
   application and acknowledge it on B. Use a stable effect key with
   destination deduplication for external ticket updates.

The home record refuses a stale startup. The verified stop prevents work
that the old home admitted earlier from continuing across the move. Keep old
binaries, unclustered instances, and direct maintenance writers away from that
namespace during the move. To move back, repeat the procedure from the latest
canonical data with a fresh generation.

## Migrate a v2 cluster consumer

Map each legacy manager to a namespace. For a pair such as
`{SupportManager, "ticket-42"}`, use namespace `"support/tickets"` and ID
`"ticket-42"`. For other key types, use a stable encoding that gives each
supported key its own ID. Replace PID lookup and get-or-start with durable
creation on the home and Address-based calls on either node.

The keyed manager in core keeps the v2 module names. This table maps v2
calls to core:

| v2 call | Core call |
| --- | --- |
| `InstanceManager.child_spec/1`, `start_link/1` | Same names. Pass `:name`, `:namespace`, `:keys`, `:members` and `:store`. |
| `InstanceManager.get/3` (get or start) | `create/3` once, then `get/2` to activate the Agent and return its PID. With `keys: :dynamic`, `create/3` also admits a new key. |
| Term keys | Pass `key_id: {module, function}` to encode each key as a stable string ID. |
| `InstanceManager.call/4` | `call/4`. It returns a `Jido.AgentServer.TurnResult`. |
| `InstanceManager.owner_node/2` | `owner_node/2`. |
| `InstanceManager.lookup/2` | `whereis/2`. It returns `{:ok, pid}` or `{:error, :not_found}` instead of `:error`. |
| `InstanceManager.cast/3` | `cast/3`. It returns after the owner admits the Signal. |
| `InstanceManager.stop/2` | `stop/2`. The durable record stays. |
| Standby replicas | `standby: 1` with `failover: :automatic`. The Store holds the state, so no replica copy exists. |
| Live transfer | `reconfigure/4` with `warm: true`. |
| The `:freeze` partition policy | `on_authority_loss: :stop`. |
| The v2 `Rebalancer` | `rebalance: [candidates: nodes_or_fun, cooldown: ms]`. Core paces joins, not keys. |
| `InstanceManager.stats/1` | `stats/1`. The counts come from the authority's placement. |
| `Topology.owner_node/3` | `Topology.owner_node/3`. Pass the namespace instead of the manager. |
| `Topology.placement/4`, `replica_nodes/4`, `leader_node/1`, `view/2` | No core call. Each key has one owner; `Jido.Instance.Mesh.rank/3` orders candidates. |
| `ClusterFormation` | `Jido.Cluster.Formation`, which starts libcluster or dns_cluster. |
| Bedrock storage | `Jido.Persistence.Bedrock`. Migrate v2 records before use. |
| Bedrock leases | `authority_lease: [ttl: ms]`, one lease for the authority instead of one per key. |

Rehearse data export and import on a copy. Verify every Address, saved state,
waiting Turn and retained result. Stop the legacy writer before final export.
Keep a consumer on the v2 package if it needs any of these features:

- The `:soft_owner` partition policy, which core does not provide because it
  allows two writers for one key.
- Per-key Bedrock leases. Core uses one authority lease instead.
- A workflow that has no verified state translation.

The standalone [Jido Cluster](https://github.com/agentjido/jido_cluster)
package remains available for v2. Core has no dependency on it.

## Place individual Agents on different nodes

Use the experimental [Mesh profile](../adr/0029-controlled-agent-placement.md)
when each Address needs its own owner. Use a separate namespace and Store.
Keep fixed-home routing for scheduled deadlines. Never run both profiles
as writers for the same data.

1. Start one supervised `Jido.Instance.Mesh` on the Store node. Supply the
   instance name, the complete Address list, the members and the Store.
   Keep the member list and Address list outside the authority for recovery.
2. Start Jido on each participant with `Mesh.options(mesh)`. Create each
   Agent on the node returned by `Mesh.owner(mesh, address)`. Use
   `Jido.call/4` from any participant. Keep a Turn ID for uncertain calls.
3. Start new participants before a planned move. Read `Mesh.topology/1`
   and give the current version and complete new member list to
   `Mesh.reconfigure/3`. Stop departing instances only after success.
   If the reply is lost, check the topology before another change.
4. If the authority stops, stop all participants and prevent their restart.
   Verify the old authority has stopped. Check the Store, Address list and
   membership before starting one new authority. Use its new PID on all
   participants. Restore existing Agents by Address on the next call.

The default mode requires a confirmed stop before ownership changes.
For `failover: :automatic`, connect every member before starting the authority.
A disconnect revokes the member even if its BEAM still runs. A replacement
owner needs a fresh node name. Read a retained result after a lost reply.
Do not repeat the Signal automatically. See the
[Distributed Waterpark tests](../../examples/26_distributed_agents/26_09_distributed_waterpark/README.md).

## Place keyed Agents with the cluster manager

`Jido.Cluster.InstanceManager` puts a string-key API on the Mesh profile.
Each key becomes the Address with the manager's namespace and the key as its
ID. The manager starts the Mesh authority, so the rules above still apply.
Applications that do not start a manager run no cluster processes.

```elixir
alias Jido.Cluster.InstanceManager, as: Manager

# On the Store node. `nodes` lists every participant's node name.
{:ok, manager} =
  Supervisor.start_child(MyApp.Supervisor,
    {Manager, name: MyApp.Park, namespace: "park", keys: ["guest-1", "guest-2"],
     members: nodes, store: {Jido.Persistence.File, path: "/data/park"}})

# On each participant, including the Store node if it hosts guests.
{:ok, _} = Supervisor.start_child(MyApp.Supervisor, {Jido, Manager.options(manager)})

# Create each guest once, then call it by key from any participant.
{:ok, address} = Manager.create(manager, "guest-1", MyApp.Guest)
signal = Jido.Signal.new!("park.visit", %{}, source: "/gate")
{:ok, result} = Manager.call(manager, "guest-1", signal, turn_id: signal.id, result_handoff: true)
```

A call with `result_handoff: true` keeps its result until you acknowledge it.
Until then, every call to that key returns
`{:error, :result_acknowledgement_required}`. Read the result by Turn ID,
record it, and acknowledge its exact Turn ID from any participant.

```elixir
{:ok, ^result} = Jido.turn_result(MyApp.Park, address, signal.id)
:ok = Jido.acknowledge_turn_result(MyApp.Park, address, result.turn_id)
```

The current owner checks the placement epoch before it stops an idle Agent,
clears the result, and restores the Agent. A stale grant returns
`{:error, :cluster_not_home}` and leaves the result intact. A planned move
returns `{:error, :cluster_busy}` while the owner handles the acknowledgement.
If the reply is lost, check the retained result before you retry.

Pass the manager PID or its `:name`. The name works on the manager's node
and on every participant that runs the Jido instance it configures.
`Manager.cast/3` returns after the owner admits the Signal. The owner holds
that admission until the Turn settles, so a planned move waits for it.
`Manager.get/2` activates a key on its owner and returns the PID, and
`Manager.whereis/2` returns the resident PID without starting it. A PID is
valid until the key moves, so route later work by key. `Manager.stop/2` stops
the resident activation after its running Turn and keeps the saved record.
`Manager.stats/1` reports the version, members, evicted nodes and key count
per owner from the authority.

Pass `keys: :dynamic` instead of a key list to admit each key when
`Manager.create/3` creates it. Keys are not created on lookup, because an
Agent record needs its module. A new manager rebuilds the key list by
scanning the Store for the namespace's Agent records, so a dynamic catalogue
needs a Store that supports `scan`, such as `Jido.Persistence.File` or
`Jido.Persistence.ETS`. Keys are strings unless you pass
`key_id: {module, function}`. That function turns an application key, such
as `{:ticket, 42}`, into a stable, nonempty string ID. `create/3` refuses a
second Agent for an ID that already exists.

`Manager.owner_node/2` returns the key's current owner, or
`{:error, :not_found}` for a key outside the catalogue.
`Jido.Cluster.Topology.owner_node/3` previews the owner for a membership
without starting anything. For a planned move, start the joining participants,
read `Manager.topology/1` and pass its version and the complete new member list
to `Manager.reconfigure/3`. It returns the sorted keys that moved, or
`{:error, :conflict}` for a stale version. Add `failover: :automatic` to the
child options to revoke a disconnected member and restore its keys on
survivors. The manager rejects a revoked node name with
`{:error, :evicted_member}`.

### Failure handling options

A participant that loses its link to the authority cannot admit work or
write, so it is already frozen. Pass `on_authority_loss: :stop` to the
manager to also stop each participant's resident activations while the link
is down. This is the core form of the v2 `:freeze` policy. The next admitted
call after the link returns restores the Agent from the Store.

Pass `warm: true` to `Manager.reconfigure/4` to activate moved keys on their
new owners right after the change is published. This replaces v2 live
transfer: the state comes from the Store, not from a copied process. With
`failover: :automatic`, pass `standby: 1` to activate a lost member's keys on
their new owners at once. The new owner is the next-ranked member, and the
Store already holds every acknowledged state, so no standby copy is needed.
A failed warm activation leaves the published change in place.

### Add nodes when they join

Pass `rebalance: [candidates: [:"park@host-c"], cooldown: 5_000]` to the
manager to add a candidate node to the membership once it connects and runs
the instance. `:candidates` can also be a function that receives a node name
and returns `true`. The manager adds one node at a time through the same
drain as `reconfigure/3`, so only the keys that the new node wins move and
unaffected activations keep running. Joins start at least one cooldown
apart. A key with an admitted request delays the join until a later attempt.
A node revoked by automatic failover never rejoins. `stats/1` lists waiting
candidates in `:joining`. v2 moved one key per tick; rendezvous placement
moves keys only by changing membership, so core paces joins instead of keys.

### Discover nodes, store in Bedrock and guard the authority

Add `{Jido.Cluster.Formation, topologies: topologies}` to start libcluster,
or `{Jido.Cluster.Formation, query: "park.internal"}` to start dns_cluster.
Add the library you use to your dependencies. Connected nodes still own
nothing until they are members, so discovery pairs well with `rebalance`.

Start your Bedrock cluster and pass your repo module as
`store: {Jido.Persistence.Bedrock, repo: MyApp.Repo}`. Each value can contain
up to 131,071 bytes. The full key, including its prefix, can contain up to
16,384 bytes. Migrate records from the v2 Bedrock storage adapter before
you use this Store. The two adapters use different record layouts.

Pass `authority_lease: [ttl: 15_000]` to the manager to hold a lease for the
namespace in its Store. A second manager on the same Store and namespace
fails with `{:error, :authority_lease_held}` while the lease is valid. The
manager renews every third of the TTL. Allow enough time for the Store
write and catalogue scan. If startup finishes too late for the first
renewal, it returns `{:error, :authority_lease_lost}`. A running manager stops with
`{:shutdown, :authority_lease_lost}` when another authority holds the lease
or when it cannot renew before expiry. Expiry uses wall-clock time, so keep
node clocks within a small fraction of the TTL. Use a Store that all
candidate authority nodes share, such as Bedrock, PostgreSQL or Redis.

For a planned stop, stop new work, let active Turns finish, and stop the
participants first. The manager cannot drain work during shutdown. On a
normal or supervised shutdown it checks its token and expires its lease
with compare-and-swap. A replacement can then start immediately. If another
manager has taken the lease, shutdown leaves that manager's record intact.

### Authority loss and recovery limits

The manager process is the only authority. If it stops, calls return
`{:error, :cluster_unavailable}` and no node can take over. The child
specification uses `restart: :temporary`, so a supervisor never starts a
second authority with a new identity. To recover, stop every participant,
start one new manager with the same catalogue, membership and Store, and
restart each participant with its new options. Saved Agents restore by key on
the next call. A lost `create/3` reply returns
`{:error, {:cluster_outcome_unknown, :create}}`. Check `owner_node/2` and
`Jido.resolve_agent/2` before you retry. After a lost call reply, read the
retained result with `Jido.turn_result/3` instead of replaying the Signal.
The manager does not move timers, guarantee exactly-once external effects or
replace its authority automatically. After a crash, loss of authority, or
failed release, wait for the last lease to expire before you start a
replacement.

### Migrate from the standalone v3 profile

The experimental v3 profile on jido_cluster `main` used the same module
names, options, return values and errors. Remove `:jido_cluster`, its path
override and `JIDO_CLUSTER_JIDO_PATH` from the consumer so that `:jido`
provides each module once.

```elixir
# Before
[
  {:jido, path: System.fetch_env!("JIDO_CLUSTER_JIDO_PATH")},
  {:jido_cluster, path: System.fetch_env!("JIDO_CLUSTER_PATH")}
]

# After
[{:jido, "~> 3.0.0-beta.4"}]
```

The Address of each key is unchanged, so saved Agents stay readable. Stop
every participant before you deploy the new build, because the old and new
authorities must not run at the same time. The v2 package also defines
`Jido.Cluster.Topology` and `Jido.Cluster.InstanceManager` with different
functions. It requires Jido v2, so the two cannot be installed together.

## Verify the setup locally

```sh
mix test.examples examples/26_distributed_agents --warnings-as-errors
```

Read [fixed-home routing](../../examples/26_distributed_agents/26_06_native_fixed_home/README.md)
and [native ticket recovery](../../examples/26_distributed_agents/26_07_native_ticket_recovery/README.md)
for runnable examples. Test the stop and recovery procedure on the target
deployment before depending on deadline recovery there.
