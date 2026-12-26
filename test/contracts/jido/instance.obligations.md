---
modules:
  - Jido.Instance.Cluster
  - Jido.Instance.Mesh
  - Jido.Instance.Mesh.Gateway
  - Jido.Instance.Options
  - Jido.Instance.RuntimeStore
  - Jido.Instance.Ownership
  - Jido.AgentOwnership
  - Jido.Cluster.InstanceManager
  - Jido.Cluster.Topology
  - Jido.Cluster.Formation
---

## Purpose

Protect Jido instance configuration, supervision identity, namespaces, Agent
lifecycle selection, and live Agent Address routing. The public `Jido` module
owns runtime operations. `use Jido` only declares instance configuration and a
supervision child. Pure `Jido.Agent.Address` value validation and encoding stay
with `jido.agent_reference`. AgentServer Turn behavior, persistence record
meaning, and downstream operation results stay with their owning components.

## Obligations

### jido.instance.I1 — Instance definition and validation

- **scope:** `use Jido`, generated instance `config/1`, `Jido.child_spec/1`, `Jido.start_link/1`
- **must:** Accept only unique `otp_app`, `namespace`, and `persistence` declaration options and require `otp_app`. Merge application configuration with runtime overrides, keep the generated module as the instance name, and validate the complete option set before any child starts. Reject non-keyword input, duplicate or unknown keys, missing or invalid names, invalid OTP applications, namespaces, debug levels, Task limits, AgentServer defaults, and persistence sources with a structured instance configuration error.
- **why:** An invalid instance must not create a partial runtime tree.
- **kind:** functional
- **status:** active

### jido.instance.I2 — Supervision identity and lifetime

- **scope:** `Jido.start/1`, `Jido.start_link/1`, `Jido.child_spec/1`, `Jido.stop/1`
- **must:** Start one named supervisor with instance-scoped Runner, Task Supervisor, registration guard, Registry, RuntimeStore, Agent Supervisor, and Wake children. Derive stable child names from the instance name. Use the same child definitions to start the home and to wait for old registrations. Support use as a child specification. Make convenience startup idempotent without changing the first live configuration. Wait for old named children to stop before replacement startup.
- **why:** Separate instances must not share process ownership or reuse a stopping child.
- **kind:** functional
- **status:** active

### jido.instance.I3 — Namespace ownership

- **scope:** `Jido.start_link/1`, `Jido.Instance.RuntimeStore.instance_namespace/1`
- **must:** Bind an optional nonempty namespace to at most one live local instance. Keep the exact binding while that instance is live, release the claim after failed startup or owner exit, and preserve it across application, shared Registry, or RuntimeStore worker restart. Admission works without Kernel distribution services.
- **why:** A stable Address namespace must identify one current local instance without becoming stuck after failure.
- **kind:** functional
- **status:** active

### jido.instance.I4 — Fixed instance runtime defaults

- **scope:** generated instance `config/1`, `Jido.Instance.RuntimeStore.instance_persistence/1`, `Jido.Instance.RuntimeStore.instance_agent_server_options/1`
- **must:** Apply runtime options after application and declared defaults. Store the validated persistence source and AgentServer defaults for the live instance. Keep those selected values fixed for that lifetime and available across RuntimeStore worker replacement.
- **why:** Consumers need one stable set of instance defaults.
- **kind:** functional
- **status:** active

### jido.instance.I5 — Agent lifecycle selection

- **scope:** `Jido.start_agent/3`, `Jido.stop_agent/3`, `Jido.whereis_agent/3`, `Jido.list_agents/2`, `Jido.resident_agent_count/2`
- **must:** Require an explicit selected instance for every Agent lifecycle function and route through its exact partition. Isolate equal Agent IDs across instances and partitions. List and count only the selected partition. Distinguish an unavailable instance or Registry from invalid input. Reject a PID operation whose explicit partition does not match its registration. Use the configured RPC timeout for remote stop ownership checks. Report a timeout or failed connection separately from a missing Agent. Inherit the instance persistence profile on managed starts by default. Honor `persistence: false` on managed and externally supervised starts in a persistent instance. Use the stop idle policy for those activations and reject checkpoint restore for them. A generated instance module must not copy these runtime functions.
- **why:** Instance and partition selection must not target another activation.
- **kind:** functional
- **status:** active

### jido.instance.I6 — Stable Address construction

- **scope:** `Jido.agent_address/3`, `Jido.create_agent/4`, `Jido.activate_agent/3`
- **must:** Build an Address only from a live stable namespace, exact Agent ID, and optional partition. Keep process and storage data out of the Address. Reject malformed Addresses, duplicate or unknown options, namespace mismatch, and operation identity conflicts before writing or starting work. Preserve the same Address identity when its namespace later binds to another local instance.
- **why:** Stable identity must not depend on one process or local instance name.
- **kind:** functional
- **status:** active

### jido.instance.I7 — Address resolution

- **scope:** `Jido.resolve_agent/2`
- **must:** Resolve the exact namespace, partition, and Agent ID through the selected instance Registry. Require a matching stable instance namespace for all Addresses, including Addresses from Agent snapshots. Return `{:ok, pid}` for the ready AgentServer. The local ID convenience `Jido.whereis_agent/3` returns a PID or `nil` for valid input. Return tagged errors from Address resolution with `not_found` when no matching worker is registered, `recovering` while the matching worker is not ready, and `unavailable` when the Registry or a resolved worker is lost. Treat a dead activation as absent even while its Registry entry remains. Resolve each operation again after worker replacement and do not replay work.
- **why:** A stable Address must not retain or reuse a stale PID.
- **kind:** functional
- **status:** active

### jido.instance.I8 — Address operation routing

- **scope:** `Jido.call/4`, `Jido.cast/3`, `Jido.submit/4`, committed reads, and controls
- **must:** Route each supported Address function to the currently resolved AgentServer and preserve its public result and caller-wait contract. Return the Pending struct directly from submit and the Status struct directly from status. Return a tagged result from call. Keep await and abandon with `Jido.AgentServer`. Return an explicit error for a missing target. Keep caller timeout separate from execution cancellation.
- **why:** The Address API must not change downstream runtime semantics.
- **kind:** functional
- **status:** active

### jido.instance.I9 — Durable Agent creation and activation

- **scope:** `Jido.create_agent/4`, `Jido.activate_agent/4`
- **must:** Require Instance persistence for durable creation. Create revision zero synchronously and return the exact Agent Address only after that write succeeds. Do not start an activation during creation. Return the current local activation when one exists. Otherwise activation must strictly restore one active durable record. It must not create a missing record or replace a tombstone or invalid record.
- **why:** Logical Agent creation must be durable before activation, and activation must not create a new Agent lifetime by accident.
- **kind:** ordering
- **status:** active

### jido.instance.I10 — Local Agent ownership transfer

- **scope:** `Jido.transfer_agent_ownership/4`, `Jido.agent_ownership/2`
- **must:** Adopt only an unowned resident Agent or transfer it with the exact current ownership value. Serialize ownership changes in one instance and partition, reject self-ownership and cycles, and return an activation-specific fence. Make one matching request ID idempotent until the next accepted transfer. Keep an accepted Turn running and keep the same child activation. Release the old owner before success is visible. Stop the child activation when the current owner activation stops. Preserve ownership across worker replacement, but release it after child activation loss, passivation, or instance stop. Keep ownership outside Agent state and durable records.
- **why:** Dynamic local ownership needs a fenced, testable lifetime boundary without claiming durable or distributed supervision.
- **kind:** ordering
- **status:** active

### jido.instance.I11 — Inactive durable definition replacement

- **scope:** `Jido.replace_agent/4`
- **must:** Replace only an inactive durable Agent at the exact stable Address and require its exact expected definition. Preserve or reset state only when the caller selects that policy. Use one compare-and-swap revision, retain the logical identity and terminal Turn receipt, advance the Agent revision, reject a conflicting definition, live activation, or nonterminal saved Turn, and never create a missing record or replace a tombstone.
- **why:** Applications with data-defined Agents need one native definition-change boundary without reading or writing persistence records directly.
- **kind:** ordering
- **status:** active

### jido.instance.I12 — Fixed-home namespace routing

- **scope:** `cluster:`, `Jido.change_cluster_home/4`, `Jido.check_cluster_home/3`, and routed Address operations
- **must:** Start only ingress on peers, require the exact canonical record before a durable home starts, and keep activation on the configured home's tree. Refuse admission if the home role is missing or a Worker has lost a monitored dependency. Route supported operations at most once. Route acknowledgements to the current home and reject a stale generation before changing a retained result. Bound the wait for activation before dispatch. Preserve a known result and report an ambiguous mutation without replay or promotion. Change the record with an exact comparison. Reject a generation previously retired by this namespace, even when the home returns to the original node.
- **why:** Reachability cannot authorize a second Agent activation.
- **kind:** functional
- **status:** active

### jido.instance.I13 — Controlled Address placement

- **scope:** `Jido.Instance.Mesh`, `cluster: [mesh: pid]`, Address routing and the mesh Store gateway
- **must:** Use an explicit membership and a stable Address. Reject stale membership changes and stale read conditions. Only the selected node can admit a routed command or write an Agent or execution record. Route a result acknowledgement from any participant to that node. Reject a stale epoch before stopping the Agent. Keep admission through the conditional write and any reactivation. Stop displaced activations before publishing a planned move. In automatic mode, revoke a disconnected member before granting its Addresses to survivors. Reject its later writes and reuse of its node name. Preserve unaffected activations. An unavailable authority cannot grant a replacement.
- **why:** Each Agent has one writer even when another node can receive a Signal.
- **kind:** functional
- **status:** active

### jido.instance.I14 — Keyed placement manager

- **scope:** `Jido.Cluster.InstanceManager`, `Jido.Cluster.Topology`
- **must:** Map each configured string key to the stable Address with the manager's namespace and the key as its ID. Start one `Jido.Instance.Mesh` authority as a temporary child named by the manager. Keep planned moves as the default and automatic member failover opt-in. Create an Agent only on its current owner, report a lost create reply as `{:cluster_outcome_unknown, :create}`, and route calls only from a participant of the same authority. Return the moved keys of a planned change and preserve Mesh errors, including `:conflict`, `:evicted_member`, `:cluster_unavailable` and `:not_found`. The placement preview must name the owner the authority selects for the same membership.
- **why:** Applications that address Agents by string key need the standalone v3 manager API in core without a second placement authority.
- **kind:** functional
- **status:** active

### jido.instance.I15 — Keyed lifecycle and asynchronous calls

- **scope:** `Jido.Cluster.InstanceManager` `cast/3`, `stop/2`, `stats/1`, `get/2`, `whereis/2`, manager references by name, `Jido.Instance.Mesh.stats/1` and `Jido.cast/3` on a Mesh participant
- **must:** Resolve a manager by PID, by its name on the authority node, or by the Jido instance name on a participant. Run activation, lookup and stop only on the key's current owner, and let a running Turn finish before a stop. Return a cast only after the owner admits it, and hold that admission until its Turn settles so a planned move waits for it. Report placement counts from the authority's state only.
- **why:** v2 Cluster users need calls and lifecycle by key without a second writer or a bypass of Mesh admission.
- **kind:** functional
- **status:** active

### jido.instance.I16 — Dynamic keyed catalogue

- **scope:** `Jido.Cluster.InstanceManager` with `keys: :dynamic` or `:key_id`, `Jido.Instance.Mesh.register/2`, `Jido.Instance.Mesh.catalogue/1` and Mesh `addresses: :dynamic`
- **must:** Admit a new key only through creation, place it by rendezvous rank at the current membership version, and refuse registration during a planned change. Recover a dynamic catalogue at authority start from the Agent records in the Store's namespace. Encode non-string keys only through the configured encoder, reject keys that it cannot encode, and never create a second Agent for an ID that already has one. Keep a fixed catalogue closed to unknown keys.
- **why:** v2 Cluster users need keys that are not known when the authority starts, without a second durable catalogue.
- **kind:** functional
- **status:** active

### jido.instance.I17 — Keyed failure handling

- **scope:** `Jido.Cluster.InstanceManager` options `standby` and `on_authority_loss`, `reconfigure/4` with `warm: true`, `Jido.Instance.Mesh.Watch`, and the `cluster: [mesh: pid, on_authority_loss: :stop]` participant option
- **must:** Validate the failure options at authority start. Tell participants to stop resident activations on authority loss only when the authority opted in, stop them while the authority is unreachable, and restore them only through a later admitted call. After a warm planned move or a standby failover, activate each reassigned key on its new owner from the Store without undoing the published change when an activation fails.
- **why:** v2 Cluster users relied on freezing a cut-off side and on fast failover; core provides both without a second source of state.
- **kind:** functional
- **status:** active


### jido.instance.I18 — Rebalance on join

- **scope:** `Jido.Cluster.InstanceManager` and `Jido.Instance.Mesh` option `rebalance: [candidates: nodes_or_fun, cooldown: ms]`, and the `:joining` field of `stats/1`
- **must:** Validate the rebalance option at authority start. Queue a connected node only when it is a candidate, not a member and not evicted, and drop it when it disconnects. Add one queued node at a time through the planned-change path, start joins at least one cooldown apart, and keep a refused node queued for a later attempt. A refused join leaves the membership version, owners and admission unchanged.
- **why:** v2 Cluster users relied on new nodes taking work without an operator; core adds a node only through the same drain-before-publish change and never readmits a revoked node name.
- **kind:** functional
- **status:** active

### jido.instance.I19 — Authority lease

- **scope:** `Jido.Cluster.InstanceManager` and `Jido.Instance.Mesh` option `authority_lease: [ttl: ms]`
- **must:** Validate the lease option at authority start. Hold one lease record per namespace in the authority's Store and write it only by compare-and-swap. Refuse to start while another authority holds an unexpired lease, and start once it has expired. Allow startup or continued service only when the next scheduled renewal precedes the lease deadline, even after a successful Store write. Stop at once if another authority takes the record, including during a renewal. On a clean stop, expire only the record that still holds this authority's token, using the condition from the same read. Allow immediate replacement after release. Leave expiry in force after a crash, loss of authority, or failed release.
- **why:** Two independently started authorities on one Store would each grant ownership; the lease makes the Store refuse the second one.
- **kind:** functional
- **status:** active

### jido.instance.I20 — Formation helper

- **scope:** `Jido.Cluster.Formation.child_spec/1`
- **must:** Start libcluster's `Cluster.Supervisor` for `:topologies` and `DNSCluster` for `:query`. Raise an `ArgumentError` that names the missing dependency when the selected library is not loaded, and when neither or both options are given.
- **why:** v2 `ClusterFormation` users need node discovery next to the manager without Jido depending on a discovery library.
- **kind:** functional
- **status:** active
