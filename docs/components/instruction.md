---
title: Jido.Instruction component
status: current
last-reviewed: 2026-12-07
---

# Jido.Instruction component

Purpose: Record the invocation value, shared compiler, and configuration contract.
Review result: Layer 2 hardening applied for `jido.instruction` (`Jido.Instruction`,
`Jido.Instruction.Compiler`, and `Jido.Instruction.Config`). One API-surface
question (`F1`) remains open pending an explicit deprecation decision.

## Public contract

| Surface | Operations and behavior |
| --- | --- |
| Construction | `new/1`, `new!/1` accept a plain atom-keyed map or keyword list with `target` and optional `kind`, `params`, `context`, and `metadata`. Reject structs, invalid declared `kind` values, removed fields (`:id`, `:action`, `:flow`, `:opts`), and unknown fields with structured errors. Return `{:ok, instruction}` or `{:error, exception}`; the bang form raises. |
| Resolution | `resolve/1,2,3` accepts an Action module, Flow module, runtime Flow, or nested Instruction. It returns a resolved value with current kind and exact target. |
| Deferred module binding | `template/2,3` returns an inert module reference with declared kind, portable plain-map metadata (`Jido.Codec.Term.valid?/1`), and empty params/context. Invalid construction raises `ArgumentError`. `bind/3,4` validates the template (including portable metadata), requires plain-map runtime context and metadata, and returns a checked Instruction or structured error. |
| Contract check | `validate/1` refreshes target classification and checks executable callbacks. It returns `:ok` or `{:error, exception}` without executing work. |
| Internal exports | `normalize!/1,2,3`, `validate_resolved/1`, `validate_template/1`, `target_kind/1`. Compiler and Config exports support Action and Flow authoring. |

Construction and resolution normalize `nil` and keyword call data to plain maps
and reject structs for `params`, `context`, and `metadata`. Nested merges are
shallow; outer keys replace inner keys. Call-site params and context replace
stored keys. Metadata has no execution-policy meaning. Removed `id`, `action`,
`flow`, and `opts` keys return `:removed_instruction_fields` errors ahead of
unknown-key checks (`:unknown_instruction_fields`). Declared `kind` values
outside `[nil, :action, :flow]` return `:invalid_kind` before target
classification.

Classification checks the current compiled module on each resolution. Action
and Flow behaviors select the kind; generated Flows use the shared Action
behavior plus their declared codec kind. A module that declares both behaviors
is rejected. Action validation requires `run/2`; Flow requires `flow/0`.
Both require `validate_params/1` and `validate_output/1`. Runtime Flow values
are accepted without those module checks. Resolution alone does not validate
all callbacks. Exec and Agent routes explicitly do that next.

Bind accepts raw non-map params until Action validation. `resolve/3` preserves
raw bound params when call-site params are empty and replaces them when
non-empty. `new/1` accepts plain map-shaped params only (including when
flattening an existing Instruction). Constructor maps are not a JSON or stored
format.

## Compiler and Config boundary

All three modules (`Jido.Instruction`, `Jido.Instruction.Compiler`, and
`Jido.Instruction.Config`) reside in Reach layer `definitions` and have a single
primary Covenant owner: `jido.instruction`
([instruction.obligations.md](../../test/contracts/jido/instruction.obligations.md)).

Compiler generates `name/0`, `description/0`, `schema/0`, `output_schema/0`,
validation delegates, `authoring_contract/0`, `__jido_codec_kind__/0`, and
`__jido_catalog_manifest__/0` for Action and Flow modules. It captures JSON
Schema errors without disabling execution and raises them when the authoring
contract is requested.

Config validates names (parameterized by kind/label for Action vs Flow),
descriptions (allowing `nil` and enforcing valid UTF-8 for both Action and Flow),
static schemas, unique keyword options (rejecting duplicate keys before
normalization), duplicate DSL declarations, IDs, and versions. It supplies
located compile errors and consistent field-scoped runtime Flow errors (`kind: :input`,
`subject`, and `details.field`) with deterministic unknown-key ordering. Neither
module owns Action execution.

Compiler exports `__using__/1`, `compile_contract/2`, and `contract!/1`.
Config exports `validate_options!/4,5`, `allow_options!/4,5`,
`compile_error!/2`, `validate_name/1,2`, `validate_config_schema/1,2`,
`validate_map_schema/1,2`, `validate_static_data/1`, `prepare!/3`,
`validate_flow/1`, `flow_name/1`, `description/1`, and `schema/2`.
These are internal support functions, not new user authoring entry points.

## Usage, duplication, and Elixir design

Exec.run/4, Exec.compile, Invoke, Flow validation/defaults, Agent Route and
Turn, AgentServer lifecycle, AI tool selection, and snapshot upgrades use
resolution or target checks. Action, Flow module compilation, and inline
Action compilation use Compiler and Config. Flow DSL parsing uses the same
Config checks. This sharing removes repeated Action/Flow metadata code.

- **F1 — Open design decision, P3:** No production call to `normalize!/3`,
  `template/3`, or `bind/4` was found in `lib/`. They have substantial direct
  tests and public contract obligations (`jido.instruction.I2`, `I4`).
  Removal of the internal `normalize!/3` helper remains deferred pending an
  explicit deprecation and consumer-migration decision.
- **F2 — Resolved:** `template/3` and `validate_template/1` now enforce plain-map
  (`not is_struct/1`) and `Jido.Codec.Term.valid?/1` portability checks on inert
  template metadata, rejecting PIDs, ports, references, functions, improper
  lists, non-byte-aligned bitstrings, and structs.
- **F3 — Resolved:** `new/1` is now a closed constructor accepting only
  `[:kind, :target, :params, :context, :metadata]`, rejecting removed fields
  (`:id`, `:action`, `:flow`, `:opts`) first and unknown fields next in
  deterministic order.
- Keep runtime context out of portable Flow call records. Keep current-module
  classification at execution boundaries. Do not add a target-kind cache that
  can survive reload with stale data.
- Compiler depends on Action validation, Instruction depends on `Jido.Codec.Term`
  (`primitives`), and Config depends on Catalog identity rules (`value_model`).
  These are valid same/lower-layer Reach dependencies. Splitting Compiler into a
  second generic DSL would add an abstraction without a new contract.

## Coverage

| Responsibility | Traces | Result |
| --- | --- | --- |
| Invocation value | Constructors, templates, portable metadata, bind, nested merge, callback checks, stale kinds, invalid kinds, struct guards, unknown fields, and raw params | Source, callers, and focused tests checked. |
| Compiler | Action/Flow metadata, schemas, validation delegates, codec/manifest generation | Authoring, inline consumers, and failure tests checked. |
| Config | Duplicate options, Action/Flow name parameterization, nil/UTF-8 descriptions, schema/static data, consistent Flow error shapes, and compile locations | Source and Action/Flow callers checked. |
| Runic protocols | Action node conversion, Flow compilation, identity document | `lib/jido/exec/runic/instruction.ex` (`execution` layer) traced. Identity is not a portable decoder. |

## Evidence, checks, and proof gaps

Covenant ownership is aligned under `jido.instruction` (Reach `definitions`),
which owns `Jido.Instruction`, `Jido.Instruction.Compiler`, and
`Jido.Instruction.Config` with active obligations `jido.instruction.I2` through
`jido.instruction.I6`. Authoring and inline contracts (`jido.action`,
`jido.action.inline`, `jido.flow`) exercise Compiler and Config behavior as
consumers without claiming duplicate primary ownership; `mix jido.covenant.align`
enforces single-owner, single-layer alignment.

## Sources

- [Instruction](../../lib/jido/instruction.ex)
- [Compiler](../../lib/jido/instruction/compiler.ex)
- [Config](../../lib/jido/instruction/config.ex)
- [Exec runtime](../../lib/jido/exec/runtime.ex)
- [Flow validation](../../lib/jido/flow/validation.ex)
- [Instruction tests](../../test/jido/instruction/instruction_test.exs)
- [Target tests](../../test/jido/instruction/target_test.exs)
- [Config tests](../../test/jido/codec/config_test.exs)
- [Config options tests](../../test/jido/codec/config_options_test.exs)
- [Instruction obligations](../../test/contracts/jido/instruction.obligations.md)
- [Instruction survivors](../../test/contracts/jido/instruction.survivors.yml)
- [Action obligations](../../test/contracts/jido/action.obligations.md)
- [Reach layers](../../.reach.exs)
