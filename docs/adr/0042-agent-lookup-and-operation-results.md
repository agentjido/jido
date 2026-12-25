# ADR 0042 Agent lookup and operation results

- Status: Proposed
- Date: 2026-12-25

## Context

An application can find a local Agent by ID or resolve a stable Address.
A caller that needs to distinguish recovery from absence must get an
explicit reason. Existing callers also pass the result of `Jido.submit/4`
directly to `Jido.AgentServer.await/2` and read fields on `Jido.status/3`.

## Decision

Keep the existing V3 contracts. Select the lookup by the information the
caller needs. Preserve the AgentServer success value when the caller uses
an Address.

| Operation | Success | Failure or absence |
| --- | --- | --- |
| `whereis_agent/3` with valid input | Local worker PID | `nil` |
| `resolve_agent/2` | `{:ok, pid}` | `{:error, reason}` |
| `status/3` | `%Jido.AgentServer.Status{}` | `{:error, reason}` |
| `submit/4` | `%Jido.AgentServer.Pending{}` | `{:error, reason}` |
| `call/4` and `turn_result/3` | `{:ok, result}` | `{:error, reason}` |
| `agent_ownership/2` | `{:ok, ownership}` or `{:ok, nil}` | `{:error, reason}` |

## Consequences

A local lookup can return `nil` when the Registry is unavailable. Use
`resolve_agent/2` when the reason determines whether to retry. A resolved
PID can still stop before the next call. A successful submission gives
the caller a handle. The caller must await or abandon it.

Changing only the target from a PID to an Address keeps the patterns for
status, submission and call results. Wrapping the two structs in `{:ok, value}`
would require callers to change these patterns and unwrap the handle.

## References

- [Issue 682](https://github.com/agentjido/jido/issues/682)
- [Public API specifications](../../test/plumbline/api_test.exs)
- [Runtime result checks](../../test/jido/public_api_test.exs)
- [Instance obligations I7 and I8](../../test/contracts/jido/instance.obligations.md)
- [Jido functions](../../lib/jido.ex)
