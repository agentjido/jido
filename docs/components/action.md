---
title: Jido.Action component
status: current
last-reviewed: 2026-12-07
---

# Jido.Action component

Purpose: Record the Action contract, its boundaries, consumers, and Covenant
ownership.

## Boundary and ownership

Action is one component in Reach `definitions`. Its inline compiler, parser,
owner hooks, validation helpers, Output envelope, and effect requests are
internal parts or proof surfaces. Action owns a unit of work; it does not own
Flow structure, execution policy, Agent state commit, or effect dispatch. It
needs no process or supervisor of its own.

Instruction owns invocation values and the shared Compiler and Config. Joi owns
schema parsing. Exec owns callback containment, retry, timeout, continuation,
handoff, and cleanup. Agent owns the meaning and dispatch of its effect
requests. Catalog owns registration.

## Public contract

| Surface | Supported contract |
| --- | --- |
| Module authoring | `use Jido.Action` requires `name:` and `run/2`. It accepts `id:`, `vsn:`, `description:`, `schema:`, and `output_schema:`. Schemas are static Joi data. Invalid configuration and a missing `run/2` stop compilation. |
| Generated API | `name/0`, `description/0`, `schema/0`, `output_schema/0`, `authoring_contract/0`, `validate_params/1`, and `validate_output/1`. The authoring contract can raise if a schema has no JSON Schema form; validation can still work. |
| Custom Action | The executable boundary requires `run/2`, `validate_params/1`, and `validate_output/1`. A minimal custom Action need not use generated metadata. Exec checks its callback results. |
| Input | Optional `on_before_validate_params/1` runs before schema parsing and must return `{:ok, map}` or `{:error, reason}`; malformed returns produce a structured `Jido.Error.InternalError`. Joi applies defaults, coercion, transforms, refinements, and the declared unknown-key policy. Normal parsed root structs become maps. |
| Result | `{:ok, map_or_output}`, optionally with a proper effect list; `{:error, reason}`, optionally with discarded effects. `:continue` and `:handoff` have specific Invoke and Handoff roles. They are not general Action success forms. |
| Output | `Output.raw/1,2`, `stream/1,2`, `batch/1,2`, `opaque/1,2`, and `preserve/1,2` carry `kind`, `value`, and plain-map `meta` (rejecting `nil`, structs, and non-maps). Stream checks do not consume the enumerable. Batch requires a proper list. Preserve applies the output schema and keeps root shape; the other kinds bypass that schema. |
| Inline host API | `use Jido.Action.Inline`, `setup!/1`, `parse_bound!/3`, `parse_callback!/3`, `compile!/3,4`, and `target!/2`. Parsed AST is a compile-time host value. Lookup guards malformed owner indices and verifies target ownership markers before returning an ordinary Action target after the owner compiles. |
| Internal support | `validate_params_for/2`, `validate_output_for/2` (reporting `"Flow output"` for compiled Flow modules and `"Action output"` for Actions), Validation parse/schema functions, and Inline Parser/Compiler/Owner exports support generated code. They do not add runtime authoring forms. |

A direct call to an Action's `run/2` does not add validation or a task.
`Jido.Exec` supplies that boundary. Effect requests are ordered opaque terms.
Exec carries them and does not dispatch them. A failed run or output check
does not expose successful effects. Output metadata has no dispatch meaning.

## Coverage and usage

| Responsibility | Source and consumer evidence | Result |
| --- | --- | --- |
| Module contract | `action.ex`; Instruction Compiler/Config; `action_test.exs`; missing-callback consumer variant | Generated metadata, valid schemas, and `on_before_validate_params/1` return guarding work. Missing `run/2`, unknown options, and non-static schemas fail. |
| Custom contract | `exec/validation.ex`, `exec/node/action.ex`; `exec/validation_contract_test.exs` | Minimal callbacks work. Invalid returns, exceptions, throws, and exits enter the Exec error boundary. |
| Input and output validation | `action/validation.ex`; `validation_test.exs`, `parse_contract_test.exs`; Flow input/output and Iterate callers | Schema policy, normalization, Flow/Action output context, and preserved shape are distinct contracts. Invalid values and schema failures return structured errors. |
| Output and effects | `action/output.ex`; `output_test.exs`; Exec Action node; Flow boundary/effect tests; Agent Flow effects | All five kinds are traced. Invalid envelopes (including `nil` and struct metadata) and improper effect lists fail. Effect order and failure behavior are checked at composition seams. |
| Inline parsing | `action/inline.ex`, `inline/parser.ex`; inline and host tests; Flow inline Steps and Agent callback authoring | Bound sources stay inert AST. Callback input, clauses, guards, context, and supported patterns work. Invalid bindings and options fail at a source location. |
| Inline compiler and owner | `inline/compiler.ex`, `inline/owner.ex`; Flow/Agent hosts; `inline_host_build_test.exs`; `test/consumers/inline_consumer` | Owner scope and private helpers survive. Typed identity, non-nil segment keys, duplicate/foreign rejection, reservations, late hooks, clean target reset on recompilation, and verified lookup are traced. Consumer compilation, recompilation, and release builds pass. |

Current callers use Validation from Exec and Flow. Flow and Agent use the
Inline host API. AI Actions use the normal Action module contract. These
consumers justify keeping a small generic Action boundary instead of adding
runtime or Agent rules to it.

## Covenant and evidence

All active Action Covenant components use `jido.*` IDs and own modules in Reach
`definitions` (`mix jido.covenant.align`):

| Covenant component | Owned modules | Obligations |
| --- | --- | --- |
| `jido.action` | `Jido.Action` | `test/contracts/jido/action.obligations.md` |
| `jido.action.output` | `Jido.Action.Output` | `test/contracts/jido.action/output.obligations.md` |
| `jido.action.validation` | `Jido.Action.Validation` | `test/contracts/jido.action/validation.obligations.md` |
| `jido.action.inline` | `Jido.Action.Inline`, `Jido.Action.Inline.Parser`, `Jido.Action.Inline.Compiler`, `Jido.Action.Inline.Owner` | `test/contracts/jido.action/inline.obligations.md` |

## Open refinement

Inline Action reservations store names and arities in a list and a map.
The map also stores the error labels. A future change can use the map for
both tasks. The owner must still check default arguments and exempt its
generated functions from the reservation check.

## Decisions and behavior to preserve

| Decision | Evidence and reason | Reopen condition |
| --- | --- | --- |
| Preserve opaque effects | Action result contract, Exec effect tests, and Agent effect consumers need caller-owned request meaning. A new Action directive type would add a domain dependency. | A concrete caller needs a common request contract. |
| Preserve normal and explicit output boundaries | Validation and Output tests distinguish normalized maps from raw, stream, batch, opaque, and preserved values. Preserve must still apply its schema. | A deliberate public output contract change. |
| Defer any `raw`/`opaque` merge | Both share validation mechanics, but their `kind` tags are public data. Both appear in guides, the public API reference, and direct tests. No production discriminator was found. This is an API decision, not a safe deletion. | Decide whether callers still need both tags and set a migration rule. |
| Preserve custom-validator containment | A custom validator can change its result or replace an envelope. Generated validator behavior does not prove that a custom implementation is valid. | The public custom Action contract changes. |
| Preserve separate parse results | `parse/3` normalizes root structs; `parse_preserving_shape/3` serves preserved outputs and iterator validation. These are not duplicate APIs. | Their consumers no longer need distinct shapes. |
| Preserve inline owner callbacks and parsed AST fields | Lexical scope, attributes, private helpers, body clauses, and host source mapping have direct tests and consumers. Identity names a declaration, not deployed code. | A new authoring contract removes one of those requirements. |

A shared Action/Flow inline compiler remains intentionally rejected: Action
bodies retain owner scope, whereas embedded Flow bodies use generated-module
scope and have different replacement guarantees.

## Sources

- [Action](../../lib/jido/action.ex)
- [Validation](../../lib/jido/action/validation.ex)
- [Output](../../lib/jido/action/output.ex)
- [Inline API](../../lib/jido/action/inline.ex)
- [Inline compiler](../../lib/jido/action/inline/compiler.ex)
- [Inline parser](../../lib/jido/action/inline/parser.ex)
- [Inline owner](../../lib/jido/action/inline/owner.ex)
- [Action tests](../../test/jido/action)
- [Custom validator tests](../../test/jido/exec/validation_contract_test.exs)
- [Consumer builds](../../test/consumers/README.md)
- [Action obligations](../../test/contracts/jido/action.obligations.md)
- [Inline obligations](../../test/contracts/jido.action/inline.obligations.md)
- [Output obligations](../../test/contracts/jido.action/output.obligations.md)
- [Validation obligations](../../test/contracts/jido.action/validation.obligations.md)
