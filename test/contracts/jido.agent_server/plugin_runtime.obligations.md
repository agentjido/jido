---
modules:
  - Jido.AgentServer.Plugin
  - Jido.AgentServer.Plugin.Callbacks
---

## Purpose

Protect generic live Plugin hosting inside one AgentServer activation. The
component owns runtime roots and Plugin callbacks. It does not own Plugin
authoring, bundled Plugin behavior, Agent evaluation, state-machine phases, or
general effect execution.

The public boundary is `Jido.AgentServer.Plugin.state/2`. Other Plugin hosting
operations and callback adapters are internal. Callback records belong to
`Jido.Plugin.Context`. The normalized runtime specification is
`Jido.Plugin.Spec.Runtime`, owned by the generic Plugin definition boundary.
This component has no DSL or forwarding facade.

## Obligations

### jido.agent_server.plugin_runtime.I1 — Runtime root ownership and reconstruction

- **scope:** `Jido.AgentServer.Plugin`, AgentServer startup and recovery
- **must:** Start each declared runtime root under the activation with its committed owned state and revision. Accept valid OTP `{:ok, pid}` and `{:ok, pid, info}` starts, track the root PID, and support a supervised root tree. Confirm owned root death during stop, startup failure, timeout, owner loss, or required group recovery. Preserve external shared resources. A bare worker cannot host runtime roots.
- **why:** Plugin process state must have one OTP owner and must be rebuilt from committed Agent state.
- **kind:** ordering
- **status:** active

### jido.agent_server.plugin_runtime.I2 — Ordered readiness boundary

- **scope:** `Jido.AgentServer.Plugin.bootstrap/2`, `Jido.AgentServer.await_ready/2`
- **must:** Start all declared roots before readiness checks. Check readiness in declaration order with the live root reference. Keep reads available, reject Turns as not ready, and publish instance lookup only after all checks pass. A caller wait timeout does not cancel startup. A readiness callback cannot wait for its own activation.
- **why:** Admission must not open while a required Plugin is not ready.
- **kind:** ordering
- **status:** retired

### jido.agent_server.plugin_runtime.I3 — Finite readiness budget

- **scope:** AgentServer Plugin bootstrap
- **must:** Use one finite readiness timeout, with 5000 ms as the default, for root startup and ordered readiness. Reject invalid values before startup. Reject results at or after the deadline even before timer delivery. Close admission immediately on expiry and confirm provisional task and root cleanup, including bounded starts and roots that trap exits.
- **why:** Plugin startup must not leave an activation indefinitely unavailable or partly owned.
- **kind:** ordering
- **status:** retired

### jido.agent_server.plugin_runtime.I4 — Ordered live admission

- **scope:** `Jido.AgentServer.Plugin.admit/2`
- **must:** Run declared admission callbacks after pure Plugin preparation and in declaration order. Supply the current root reference, prepared package input, committed owned state and revision, source Signal, caller context, and Agent identity. Accept one package-owned transient runtime input. Support a Plugin with no runtime root. A rejection, exception, or invalid result must prevent execution and commit.
- **why:** A Plugin can supply a portable version at admission so that recovery must repeat the read and match the version. Its live value stays out of the continuation.
- **kind:** functional
- **status:** active

### jido.agent_server.plugin_runtime.I5 — Owned admission work

- **scope:** live Plugin admission callbacks
- **must:** Keep prepared input, caller context, Signal, Agent state, and each Plugin's owned state separate. Run admission as owned Turn work so reads, the Turn deadline, cancellation, cleanup, and reentrant request rejection remain effective.
- **why:** A live callback must not weaken Turn isolation or move transient values into Agent state.
- **kind:** ordering
- **status:** retired

### jido.agent_server.plugin_runtime.I6 — Ordered commit notification

- **scope:** `Jido.AgentServer.Plugin.after_commit/3`
- **must:** Notify selected `after_commit` callbacks in declaration order after each successful commit, including commits with no Directives. Supply the exact committed owned state, Agent identity, Turn ID, revision, instance, and partition. Reply to the caller before callbacks, and hold later Turns until callbacks and effects finish. Use the current root reference.
- **why:** Plugins must observe only committed state and one ordered revision stream.
- **kind:** ordering
- **status:** active

### jido.agent_server.plugin_runtime.I7 — Commit callback failure and budget

- **scope:** post-commit Plugin callbacks
- **must:** Use one finite commit timeout, with 5000 ms as the default, for the complete commit-callback batch. Accept validated instance defaults and explicit overrides. Check the deadline before accepting results. On error, exception, invalid result, or timeout, stop later callbacks and effects, confirm callback cleanup, and keep the successful committed Agent, revision, and Turn result.
- **why:** A Plugin notification failure must not undo a commit or leave owned work active.
- **kind:** ordering
- **status:** retired

### jido.agent_server.plugin_runtime.I8 — Outbound Signal preparation

- **scope:** `Jido.AgentServer.Plugin.Callbacks.prepare_outbound/5`
- **must:** Run declared outbound preparation callbacks in reverse declaration order before `Reply`, `Emit`, `AgentSend`, or `ParentSend` delivery. Give each callback its current root reference, owned committed state, Signal context, and owner options. Validate the complete Signal after every transform and stop at the first explicit error, exception, or invalid result. A Plugin without this callback leaves the Signal unchanged. A `Reply` transform must keep its ID, causation, and trace.
- **why:** Live Plugin transforms must preserve one valid outbound Signal and must not expose another Plugin's owned state.
- **kind:** functional
- **status:** active

### jido.agent_server.plugin_runtime.I9 — Directive ownership and context

- **scope:** `Jido.AgentServer.Plugin.dispatch/3`
- **must:** Select the declared live Plugin owner before any fallback handler. Dispatch owned Directives in batch order after all commit callbacks. If the owner only reduces the Directive, mark it complete without a dispatch call and continue with the next effect. Supply only the current root reference, committed owned state and revision, source and effective Signals, transient Turn context, Agent identity, instance, and partition.
- **why:** A Plugin Directive needs one declared owner and a narrow committed context.
- **kind:** functional
- **status:** active

### jido.agent_server.plugin_runtime.I10 — Directive callback failure

- **scope:** live Plugin Directive dispatch
- **must:** Treat a returned error, exception, invalid result, or deadline expiry as an effect failure. Stop later effects, terminate owned callback work, and preserve the successful committed Agent, revision, and Turn result.
- **why:** External Plugin work must fail after, not through, the commit boundary.
- **kind:** ordering
- **status:** retired

### jido.agent_server.plugin_runtime.I11 — Callback ownership boundary

- **scope:** live admission, commit, and Directive callbacks
- **must:** Do not run commit or Directive callbacks for a rejected batch or failed Turn. Keep inspection available while callbacks run. Reject synchronous Turn requests from owned callback work. Keep callback child work linked until the callback returns. Stop owned callback work on activation stop or callback timeout. Resources that must survive callback return belong in the supervised runtime root.
- **why:** Callback lifetime must be explicit and must not create detached work or a reentrant deadlock.
- **kind:** ordering
- **status:** retired

### jido.agent_server.plugin_runtime.I13 — Public live Plugin API

- **scope:** `Jido.AgentServer.Plugin.state/2`, `Jido.Plugin.Context.Admission`, `Jido.Plugin.Context.Commit`
- **must:** Keep Plugin-owned state reads on the live `Jido.AgentServer.Plugin` owner. Consume the generic, read-only admission and commit callback records. Keep callback adapters and normalized runtime specifications internal. Do not add a Plugin-runtime DSL or a forwarding state facade.
- **why:** Plugin authors need stable callback data and one direct state-read owner.
- **kind:** functional
- **status:** active

### jido.agent_server.plugin_runtime.I14 — Terminal commit approval

- **scope:** `Jido.Plugin.before_commit/3` and the terminal AgentServer Turn
- **must:** Run the single state owner's callback with the validated candidate, next revision, transient admission input, and Jido persistence flag before the terminal save or publish. A rejection keeps the prior Agent state and skips post-commit hooks. A durable Flow records the failed Turn. Only a Store transaction can commit a Plugin change with a durable checkpoint. Reject a request for an unsupported transaction.
- **why:** The caller needs to know whether the proposed state passed validation or the authoritative state write succeeded.
- **kind:** ordering
- **status:** active

### jido.agent_server.plugin_runtime.I15 — Read Ecto-backed Agent state

- **scope:** Snapshots and Action or Flow context for Ecto-backed Agents
- **must:** Query the row by Agent ID for each snapshot. Report a missing row or unavailable Repo. Start no Turn and advance neither Jido revision. Expose the row read at admission in `context.agent_state` for the entire Turn, including after recovery. Give Jido-owned fields precedence. Exclude observed SQL fields from committed Jido Agent state and checkpoints of that state. A candidate state can carry unchanged SQL fields. Require an update Directive to change SQL fields.
- **why:** Expose Ecto state through the normal state interfaces and keep each Turn consistent.
- **kind:** functional
- **status:** active
