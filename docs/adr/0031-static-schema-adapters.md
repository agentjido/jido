# ADR 0031: Import schemas through explicit Joi adapters

- Status: Proposed
- Date: 2026-12-18

## Context

Action authors need to reuse declarations from other libraries. Both Jido
and ReqLLM inspect Zoi data. Tool resolution and execution can parse the
same values several times. Stored values have stricter rules.

## Decision

Keep Zoi native. Use `Jido.Joi.from/3` and `from!/3` to invoke an explicit
adapter during schema construction. Require a static schema. Keep library
dependencies with their adapters. Jido has an optional GuardedStruct adapter.
AshJido owns Ash type semantics. The application selects trusted modules.

## Consequences

Consumers continue to parse and export the same schema representation.
Adapters must document lossy projections and test repeated parsing.
GuardedStruct transforms cannot be used in stored state. New libraries
can implement the behaviour without changing Jido's public functions.

## References

- [Schema adapter plan](../plans/2026-12-18-joi-guarded-struct.md)
- [Joi component](../components/joi.md)
