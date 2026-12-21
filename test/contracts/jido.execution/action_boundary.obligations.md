---
modules: [Jido.Exec.ActionBoundary, Jido.Exec.Validation]
---
# Action execution boundary obligations

## Purpose

Check Action execution through the Jido boundary and its native Runic component.
These obligations refine `ACT-001` through `ACT-004`, `EXEC-001`, `ERROR-001`
and `EFFECT-002`. Runic scheduling remains owned by Runic.
The shared validation module is also checked through its root and nested Flow
callers. This does not establish complete Flow contract coverage.

### jido.execution.action_boundary.I1 — Invalid input stops work before the callback
- **scope:** `Jido.Exec.ActionBoundary`, `Jido.Exec.Validation`
- **must:** Validate input before Action work in direct and Flow calls. Reject missing and invalid fields and malformed input preparation results without calling run/2. Preserve input error details and unknown root keys permitted by the schema. Shared Action and Flow callback validators must return maps on input success and preserve valid transformations exactly once.
- **kind:** functional
- **status:** active

### jido.execution.action_boundary.I2 — Callback failures retain public failure data
- **scope:** `Jido.Exec.ActionBoundary`, `Jido.Exec.Validation`
- **must:** Contain callback raises, throws, exits, returned errors and unsupported return shapes as the documented Jido error types. Preserve useful reason, phase, Action and source details and original stacktraces. Failed callbacks expose no executable effects. Only an Invoke expander can return a continuation. Only a Handoff selector can return a handoff.
- **kind:** functional
- **status:** active

### jido.execution.action_boundary.I3 — Output validation follows successful Action work
- **scope:** `Jido.Exec.ActionBoundary`, `Jido.Exec.Validation`
- **must:** Validate normal output after the callback. Reject invalid callback output before a custom validator can conceal it. Reject invalid output and invalid output validator returns with structured errors, including scalar validator success and malformed envelopes. Discard requested effects on rejection. Preserve valid output and Flow output context without repeating Action work.
- **kind:** functional
- **status:** active

### jido.execution.action_boundary.I4 — Intentional envelopes and effects preserve their meaning
- **scope:** `Jido.Exec.ActionBoundary`
- **must:** Preserve valid raw, batch, opaque and stream envelopes through direct and Flow calls. Keep streams lazy. Accept an optional proper list of effect requests, retaining order and duplicate requests. Reject raw non-map success and malformed effect lists. Keep output metadata separate from effects.
- **kind:** functional
- **status:** active

### jido.execution.action_boundary.I5 — Compilation and reconstruction retain executable meaning
- **scope:** `Jido.Exec.Compiler`, `Jido.Exec.Node.*`, `Runic.Component`, `Runic.Identity.Projectable`
- **must:** Compile supported Action and Flow targets to executable Runic workflows without running Action work. Reconstruction from the Runic build log retains equivalent public results. Runtime context stays outside stored component definitions. Private node layout, port records, hashes, and source AST are normal implementation checks, not additional public promises.
- **kind:** functional
- **status:** active

### jido.execution.action_boundary.I6 — Call options and targets reject malformed policy
- **scope:** `Jido.Exec.compile/2`, `Jido.Exec.run/4`, `Jido.Exec.result/2`
- **must:** Return documented configuration errors for invalid executable targets and supported option containers, including root component options and concurrency. Retain useful option and value details. Direct Runic lookup and control errors remain Runic values.
- **kind:** functional
- **status:** active

### jido.execution.action_boundary.I7 — Collection Action calls retain ordered values and failure data
- **scope:** `Jido.Exec.Node.Map`
- **must:** Map Action calls preserve input order, duplicate items and their stable item IDs. Collected Action failures retain node, target, item position and retry data without a stacktrace. Reference failures retain their own paths without invented item identity. Failed items expose no effects. Component reconstruction retains public behavior.
- **kind:** functional
- **status:** active

### jido.execution.action_boundary.I8 — Invoke and Handoff Action calls preserve control and effect rules
- **scope:** `Jido.Exec.Node.Invoke`, `Jido.Exec.Node.Handoff`, `Jido.Exec.Node.FlowTarget`
- **must:** An Invoke expander can select a valid Action or Flow target through a continuation. Reject invalid targets with the Invoke node detail. Permit an Invoke Handoff only at the sole terminal whose complete result is the Flow output. Handoff checks one successor and preserves its original portable input for execution. The current graph cannot continue after a Handoff. Returned callback errors keep their reason and expose no effects. Successful effects must form a proper list. Reconstructed Invoke and Handoff components retain equivalent behavior.
- **kind:** functional
- **status:** active

### jido.execution.action_boundary.I9 — Loop calls retain position and reject invalid state
- **scope:** `Jido.Exec.Node.Reduce`, `Jido.Exec.Node.Iterate`
- **must:** Reduce Action and Flow body failures retain node and item position, including item IDs and state revisions. Iterate Action and Flow body failures retain the iteration position and state revision. A child Flow failure retains its node path. Reduce and Iterate accept built Flow bodies and preserve their steps during inspection, serialization and reconstruction. Reject non-enumerable Reduce input and unsupported initial values. Iterate rejects invalid initial State, failed State schemas and exhausted limits. These failures expose no executable effects.
- **kind:** functional
- **status:** active

### jido.execution.action_boundary.I10 — Durable boundaries contain process-local values
- **scope:** `Jido.Durable`, `Jido.Durable.Runtime`, `Runic.Runner`
- **must:** Reject process handles at Jido durable input and checkpoint boundaries before persistence. Accept safe local structs through bounded local identity. Direct Runic callers own input portability. A duplicate Runner start must keep the existing Worker intact.
- **kind:** functional
- **status:** active
