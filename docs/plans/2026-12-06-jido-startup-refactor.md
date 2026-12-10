# Jido startup refactor

Status · Implemented

Last reviewed · 2026-12-06

## Target

Keep one OTP application. Jido.Supervisor starts
Jido.GlobalRegistry, Jido.Exec.TaskSupervisor, and the one-time
Jido.Catalog.Discovery task. The host supervises its named Jido Instances.

| Order | Result | Acceptance check |
| --- | --- | --- |
| 1 | Rename the shared Registry and use keys scoped by resource type. | Standalone and scoped Bus lookup, custom Registries, named dispatch, and Registry restart. |
| 2 | Bind each namespace for the lifetime of its Instance supervisor. Read the value from that Instance's runtime table. | Concurrent admission, failed startup, owner exit, application restart, and fixed-home peers. |
| 3 | Put Blackboard names in the Instance Registry. Use an Instance-scoped lifetime lock to protect retirement through Registry replacement. | Same-name boards in separate Instances, retirement during recovery, and cross-node read and patch. |
| 4 | Start only the shared services. Let the host supervise optional services directly. | Plain application boot, committed Agent Turn, ETS owner restart, and AI handler cleanup. |

The root supervisor owns the bounded table of Agent startup errors. An
Agent can report a failed activation after a Registry restart and without
the ETS persistence adapter.

## Verification

The focused startup, Instance, persistence, and AI telemetry checks passed
150 tests. A fresh BEAM boot showed two permanent root children and
retained an Agent startup error without an ETS persistence owner. The
startup test committed an Agent Turn. The namespace test held a live
Instance claim across a full Jido application restart. In 40 fresh
application starts, the Registry recovered a supervised Bus after a forced
exit while the Exec Task Supervisor kept its PID.

The main suite passed 3,358 checks, and Covenant covered all 301 obligations.
The integration suite passed all 416 tests on a separate run after a stop
timeout in the Purpose Loop example.
Authoring, property, fuzz, load, peer, benchmark, and `mix quality` checks
passed. The offline LiveView check and the fleet runner also passed with
an ETS owner in the host tree.
