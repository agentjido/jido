# 06_08 Runtime Inspection

A debugger reads committed Agent state and runtime phase through public APIs.

## What you will learn

- How `agent/2`, `snapshot/2`, and `status/2` describe a running Agent.
- How `plugin_state/3` and `children/2` expose bounded public runtime views.
- How to enable, read, and bound the debug history.
- How to redact private fields before inspection data leaves the application.

## Read the code

The [test](agent_live_debugger_test.exs) sends a record Signal with result
`done`. Follow the [debugger](agent_live_debugger.ex) to the snapshot. Compare
the fields that survive with the sensitive value that the test excludes.

## Run it

```sh
mix test.examples examples/06_agent_server/06_08_runtime_inspection --warnings-as-errors
```

Expected result: the debugger returns committed public state, Plugin state,
child data, and revision data without the secret field. It remains safe while
test support holds an active Turn.

## Important behavior

Inspection does not change the Agent. During active work, the snapshot still
contains the last committed state while status reports a non-idle phase.

Debug history is off by default. Start with `debug: true` to collect terminal
Turn summaries. `debug_max_events:` sets the bound. `history/1` returns entries
in commit order. Entries exclude Agent state and full Signals.

## Limits

The redaction policy is application code. The example selects public domain
fields instead of copying and then removing known secrets. Jido does not infer
which domain fields are secret. Semantic Telemetry remains in the next lesson.

`children/1` lists owned Agents, not Plugin runtimes. `Server.snapshot/1` is a
live Agent value with a runtime revision. `Persistence.snapshot/1` produces a
portable saved value. The redacted debugger view is neither of these snapshots.

Previous: [Managed Jobs](../06_07_managed_jobs/README.md) |
Next: [Definition Changes](../06_10_definition_changes/README.md)
