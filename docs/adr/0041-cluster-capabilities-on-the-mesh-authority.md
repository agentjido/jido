# ADR 0041 Cluster capabilities on the Mesh authority

- Status: Accepted
- Date: 2026-12-24
- Decision: Mike approved the six-PR delivery split and every verdict as
  written. The Changed-form entries enter core in the form described here.
  `:soft_owner` and per-key Bedrock leases stay out of core, and the
  authority lease replaces the leases.

## Context

[#691](https://github.com/agentjido/jido/issues/691) moves the Jido Cluster
v3 keyed facade into core. Mike widened the scope: the capabilities that only
the standalone v2 package offers should also become core features. They must
be designed for v3 rather than copied from v2. The
[support matrix](https://github.com/agentjido/jido/issues/691#issuecomment-8041247527)
lists those capabilities and the v2 tests that prove them today.

The two runtimes use different ownership models. In v2, each key has a
`KeyRuntime` with a primary and a standby. A per-manager supervisor runs the
monitors, and Bedrock leases can fence a key without a central process. In v3,
one `Jido.Instance.Mesh` authority owns placement, admission and every Store
write for a namespace ([ADR 0029](0029-controlled-agent-placement.md),
obligation `jido.instance.I13`). Its invariant is that each Agent has one
writer. A Turn commits to the Store before its reply, so the Store holds the
acknowledged state.

The constraints are:

- Mesh stays the single authority.
- Clustering stays opt-in.
- Unclustered startup stays unchanged.
- Provider dependencies stay optional.

## Decision

Build every capability as an option of `Jido.Cluster.InstanceManager` or the
Mesh authority it starts. Each capability either goes through the authority's
admission and Store gateway, or reads the authority's state. No capability
adds a second writer, a second source of truth, or a process to unclustered
applications. No capability adds a compile-time dependency to `:jido`.

The manager accepts its PID or its instance name. Mesh already registers
`Module.concat(name, MeshAuthority)`, so a name gives the stable reference
that v2 users had without changing the v3 API.

Each entry below gives the core API, the fit with Mesh and the tests that will
prove it. Three verdicts are possible:

- **Fits** means the capability enters core as described.
- **Changed form** means it enters core with different semantics from v2, for
  the stated reason.
- **Conflicts** means the capability stays out of core and the entry gives
  the alternative.

### Calls and lifecycle by key

**1. `cast/3` by key. Fits.**

- *API:* `InstanceManager.cast(manager, key, signal) :: :ok | {:error, term()}`.
  It returns `:ok` once the owner has admitted the Signal. It returns an error
  when admission fails. Pass `turn_id:` to retain the result.
- *Mesh fit:* Mesh now rejects casts (`:unsupported_mesh_operation`), because
  the caller holds the admission grant for the whole Turn. The owner node will
  instead run the Turn under `Mesh.admitted/4` in a task supervised by the
  instance. The grant moves from the caller to that task, so a planned move
  still waits for the Turn, and a revoked owner still cannot commit.
- *Proof:* peer tests cover a cast from a non-owner that commits on the owner;
  a cast in flight that blocks a planned move with `:cluster_busy`; and a cast
  after the owner is lost that commits exactly once on the survivor. The
  Waterpark example checks that a cast commits on a Mesh owner.

**2. `stop/2` by key. Fits.**

- *API:* `InstanceManager.stop(manager, key) :: :ok | {:error, term()}`.
  It stops the resident activation and keeps the durable record.
- *Mesh fit:* the call routes to the owner after `check_member/2`, like
  `create/3`. It drains the activation and lets the next call restore it, as a
  planned move does for one Address.
- *Proof:* stopping from a non-owner, then calling the key, restores the saved
  state. A running Turn finishes before the stop, as `Jido.stop_agent/3` does.

**3. `stats/1`. Fits.**

- *API:* `InstanceManager.stats(manager)` returns the version, members, failover
  mode, evicted nodes, the key count per owner, and whether a change is pending.
- *Mesh fit:* this is a read-only `Mesh.stats/1` call on the authority's state.
  It reads no participant state, so it does not race with placement.
- *Proof:* unit tests check that the counts match `owner_node/2` for every key
  and that the result changes after a move and after an eviction.

**4. PID lookup. Fits, with a stated limit.**

- *API:* `InstanceManager.whereis(manager, key) :: {:ok, pid()} | {:error, :not_found}`
  returns the resident activation on the owner without starting it.
  `InstanceManager.get(manager, key) :: {:ok, pid()} | {:error, term()}`
  activates the key on its owner with `Jido.activate_agent/3`.
- *Mesh fit:* a PID is a hint that is valid until the next move. Direct
  `AgentServer.call/2` on a displaced PID already returns `:cluster_unavailable`,
  and the Store gateway already rejects its writes, so exposing PIDs adds no
  second writer. The documentation will tell callers to route by key.
- *Proof:* peer tests check that `get/2` returns a PID on the owner, and that
  after a move the old PID's calls and writes are rejected while `whereis/2`
  returns the new PID.

**5. Arbitrary keys. Changed form.**

- *API:* the new option `keys: :dynamic` admits keys at `create/3` instead of
  from a fixed list. Keys stay strings. A new `:key_id` option takes a
  function that encodes an application term to a stable string ID. Core does
  not choose a term encoding, because `:erlang.term_to_binary/1` does not
  promise stable bytes across OTP releases.
- *Mesh fit:* today the authority receives a fixed Address list at start.
  Dynamic keys add a `{:register, address}` operation on the authority. On
  authority restart, the catalogue comes from a `Store.scan/4` of the
  namespace, so the Store remains the only durable catalogue and operators no
  longer keep the key list outside the authority. A dynamic catalogue
  therefore needs a Store that supports `scan`: File and ETS today. v2 created a key lazily on
  any lookup. Core requires an explicit `create/3`, because an Agent record
  needs its module.
- *Proof:* tests create unknown keys and check their placement. They restart
  the authority with only the Store and check that every key keeps its owner
  and state. A test checks that a key encoder producing duplicate IDs is
  rejected at create.

### Partitions and handoff

**6. The `:freeze` partition policy. Already in core, plus a cleanup option.**

- *Mesh fit:* a participant cut off from the authority cannot admit a command
  or write, so it already freezes. v2 also stopped the minority's agents. Core
  adds `on_authority_loss: :stop`, which stops resident activations when the
  participant's link to the authority node goes down. This frees memory and
  makes the frozen state visible.
- *API:* the option goes in the participant options returned by `options/1`.
- *Proof:* a peer test disconnects a participant and checks that its
  activations stop. After reconnection, a call restores the state with the
  next revision.

**7. The `:soft_owner` partition policy. Conflicts.**

- *Reason:* v2 promotes a standby on each side of a split and reconciles after
  the split heals. That allows two writers for one key, which I13 forbids. The
  Store gateway would reject one side's writes anyway, so the policy would
  only add lost work.
- *Alternative:* automatic failover keeps the authority's side available.
  Availability on both sides needs a replicated authority, such as a quorum
  group that holds the grants. I propose that as a separate design, not as
  part of this work.

**8. Live transfer. Changed form: warm restore.**

- *Reason:* v2 ships the in-memory snapshot to the target, so moves work with
  storage that is not shared. Under Mesh, every Store is reached through the
  authority's gateway and is therefore shared, so the v2 motivation does not
  apply. Shipping a snapshot would bypass the Store revision check that fences
  a stale writer.
- *API:* `reconfigure(manager, version, members, warm: true)`. After publish,
  each new owner calls `Jido.activate_agent/3` for its displaced keys, so the
  first call after a move does not pay the restore cost.
- *Proof:* a peer test checks that warm moves leave the displaced keys
  resident on their new owners before any call, at the saved revision, and
  that a failed warm activation does not undo the published version.

**9. Hibernate and thaw handoff. Already in core.**

- *Mesh fit:* `reconfigure/3` stops displaced activations after they persist,
  and the next call restores them from the Store. This is the v2
  `:hibernate_thaw` mode. The migration guide maps the v2 option name to the
  default behavior.
- *Proof:* the existing planned-move tests: the keyed peer test and the
  Waterpark examples.

**10. Standby acknowledgements. Changed form: warm standby.**

- *Reason:* in v2, a synchronous acknowledgement from the standby protects
  state without shared storage. In core, a Turn commits through the
  authority to the Store before it replies, so the Store already holds every
  acknowledged state. A standby as a second durability source would create a
  second truth.
- *API:* the option `standby: 1` makes the authority name the next-ranked
  member as each key's standby. In automatic failover, the authority moves the
  key to its standby, which matches rank order today, and asks the standby to
  activate it at once. The standby keeps no state of its own.
- *Proof:* a peer test kills the owner and checks that the key is resident on
  its standby before the next call, with the last committed revision.

**11. Automatic rebalance on join. Changed form.**

- *Reason:* ADR 0029 forbids adding members automatically when a node
  connects, because a revoked node name could return with stale workers. v2
  moved at most one key per tick. Rendezvous placement moves keys only by
  changing membership, so pacing by key does not apply.
- *API:* the option `rebalance: [candidates: nodes_or_fun, cooldown: ms]`.
  When a candidate node connects and passes `check_member/2`, the authority
  calls its own `reconfigure` path with that node added, at most once per
  cooldown. Evicted names are never candidates.
- *Mesh fit:* the authority uses the same drain-before-publish path, so a busy
  key delays the join instead of breaking it.
- *Proof:* peer tests check that a candidate joining moves only the keys it
  wins, that a non-candidate or evicted node is never added, and that a busy
  key retries after the cooldown.

### Coordination and storage providers

**12. Bedrock leases. Conflicts.**

- *Reason:* per-key leases make the lease store the owner of each key. That
  competes with the Mesh authority, which I13 makes the only grantor.
- *Alternative:* an authority lease. When `authority_lease: [ttl: ms]` is
  set, the authority holds a lease record in its Store through
  `compare_and_swap`. It renews the lease and stops serving when renewal
  fails. A second authority cannot start while the lease is held. This closes
  the gap that ADR 0029 lists: no protection against two independently
  started authorities. It works with any Store that supports compare-and-swap,
  including Bedrock. On a clean stop the authority expires its own lease
  with the read condition and holder token. The Store has no conditional
  delete. The owner must drain work before stopping the authority. Store
  the node name as text so a new VM can decode a lease without an existing
  atom for the previous node. Check the remaining time after startup and
  each renewal. A successful Store reply can arrive after expiry.
- *Proof:* tests check that a second authority on the same Store is refused,
  that the first stops before its lease expires when it cannot renew, and that
  a new authority starts immediately after release or after expiry on a
  crash. A delayed write cannot start or renew an authority with an expired
  lease. A concurrent takeover keeps the new holder's record intact.

**13. Bedrock storage. Fits.**

- *API:* the new module `Jido.Persistence.Bedrock`, which implements the
  `Jido.Persistence.Store` behaviour.
- *Mesh fit:* it is an ordinary Store behind the authority's gateway. Like
  `Jido.Persistence.Redis` with `:command_fn`, it takes the application's
  repo through an option and calls it at runtime. Only the test environment
  depends on Bedrock.
- *Proof:* the shared Store contract suite in
  `test/support/jido_persistence/contracts/store.ex` runs with an in-memory
  repo double. The opt-in **External services** job runs the same contract,
  contended writes, range scans, size limits and lease handoff on a real
  single-node Bedrock cluster.

**14. ClusterFormation. Changed form: documentation, with an optional child.**

- *Reason:* node discovery belongs to the application release, and
  libcluster and dns_cluster each already ship a child specification.
  Membership in a Mesh is explicit, so connecting nodes never grants
  ownership.
- *API:* the guide shows libcluster and dns_cluster children next to the
  manager. The helper `Jido.Cluster.Formation.child_spec/1`
  starts whichever of the two libraries is present, using
  `Code.ensure_loaded?/1`, and raises a clear error when neither is.
- *Proof:* a unit test covers the missing-library error. A test-only
  dependency checks that the child starts libcluster's `Cluster.Supervisor`.

## Consequences

Users of the v2 package get a core path for every capability.

- Calls and lifecycle by key, statistics, PID lookup and Bedrock storage
  keep their v2 meaning.
- Arbitrary keys, live transfer, standby acknowledgements, rebalance on join
  and ClusterFormation change form so that the Store and the authority stay
  the only truth.
- `:soft_owner` and per-key Bedrock leases do not enter core. The authority
  lease and a future replicated authority are their alternatives.
- `:freeze` and hibernate-and-thaw are already core behavior.

The authority's responsibilities grow: dynamic registration, standby
selection, rebalance policy and its own lease. Each runs in the authority's
mailbox, so placement changes and Store writes stay serialized. The
authority remains a throughput limit and, without a replicated design, a
single point of failure.

Users switch from v2 by data migration, not in place, as the guide describes.
The v2 package stays available until consumers verify the core path.

### Delivery

The work ships as six stacked pull requests:

1. agentjido/jido#692: the keyed facade from #691 and this ADR.
2. Calls and lifecycle by key: references by name, `cast/3`, `stop/2`,
   `stats/1`, `get/2` and `whereis/2`. This needs the Mesh admission change
   for casts.
3. Dynamic keys: `keys: :dynamic`, `:key_id` and the Store-scanned catalogue.
4. Failure handling: `on_authority_loss: :stop`, warm moves and warm standby.
5. Rebalance on join, with candidates and cooldown.
6. Providers: the Bedrock Store, the authority lease and the formation
   helper.

Each pull request adds its obligations to `jido.instance` and its
peer tests, and updates this ADR's status for its entries.

## References

- [ADR 0029](0029-controlled-agent-placement.md)
- [Support matrix on #691](https://github.com/agentjido/jido/issues/691#issuecomment-8041247527)
- [jido_cluster v2 runtime](https://github.com/agentjido/jido_cluster/tree/c942541b2af95135c481da9733ec741e35a0168d/lib/jido_cluster)
- [Mesh authority](../../lib/jido/instance/mesh.ex)
- [Store behaviour](../../lib/jido/persistence/store.ex)
