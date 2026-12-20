---
modules:
  - Jido.Flow
  - Jido.Flow.Builder
  - Jido.Flow.Codec
  - Jido.Flow.Codec.Limits
  - Jido.Flow.Codec.Paths
  - Jido.Flow.Codec.Reader
  - Jido.Flow.Codec.Value
  - Jido.Flow.Codec.Writer
  - Jido.Flow.Component
  - Jido.Flow.DSL
  - Jido.Flow.DSL.Authoring
  - Jido.Flow.DSL.Await
  - Jido.Flow.DSL.AwaitOption
  - Jido.Flow.DSL.Choice
  - Jido.Flow.DSL.ChoiceMacros
  - Jido.Flow.DSL.ChoiceOption
  - Jido.Flow.DSL.Entity
  - Jido.Flow.DSL.Extension
  - Jido.Flow.DSL.Handoff
  - Jido.Flow.DSL.InlineStep
  - Jido.Flow.DSL.Invoke
  - Jido.Flow.DSL.Iterate
  - Jido.Flow.DSL.IterateMacros
  - Jido.Flow.DSL.IterateState
  - Jido.Flow.DSL.Lowerer
  - Jido.Flow.DSL.Macros
  - Jido.Flow.DSL.MapNode
  - Jido.Flow.DSL.ModuleCompiler
  - Jido.Flow.DSL.Otherwise
  - Jido.Flow.DSL.Output
  - Jido.Flow.DSL.Parallel
  - Jido.Flow.DSL.ParallelAction
  - Jido.Flow.DSL.ParallelMacros
  - Jido.Flow.DSL.Reduce
  - Jido.Flow.DSL.Schema
  - Jido.Flow.DSL.Selection
  - Jido.Flow.DSL.SelectionMacros
  - Jido.Flow.DSL.Scope
  - Jido.Flow.DSL.SourceMap
  - Jido.Flow.DSL.Step
  - Jido.Flow.DSL.Timer
  - Jido.Flow.DSL.TimerOption
  - Jido.Flow.DSL.ValueParser
  - Jido.Flow.Defaults
  - Jido.Flow.Definition
  - Jido.Flow.Extension
  - Jido.Flow.Graph
  - Jido.Flow.Identity
  - Jido.Flow.Inspection
  - Jido.Flow.Preparation
  - Jido.Flow.Ref
  - Jido.Flow.Validation
  - Jido.Flow.Value
---
# Flow public promise obligations

## Purpose

Check selected behaviors in the [public Flow API](../../../guides/reference/public-api-reference.md#flows-and-expressions). The module reference defines the supported API. Passing tags are evidence for these facets, not complete branch or acceptance-matrix coverage.

### jido.flow.I7 — Authoring forms preserve one Flow meaning
- **scope:** `Jido.Flow.new/1, Jido.Flow.__using__/1, Jido.Flow.Codec`
- **must:** DSL, public data definitions, and stored documents produce equivalent validated Flow meaning for supported components, references, schemas, and outputs. Resolve literal module aliases in the declaration scope. Authored Flow components wait for their target modules in parallel compilation, including in generated inline Flows. Reject duplicate literal map keys after key conversion. Generated module plans use the module input callback and keep DSL source locations. Direct Flow structs use their data schemas.
- **kind:** functional
- **status:** active

### jido.flow.I8 — Dependencies and explicit output define valid graphs
- **scope:** `Jido.Flow.new/1, Jido.Flow.validate/1, Jido.Flow.dependencies/1`
- **must:** References and needs create dependencies; source order does not. Require explicit non-nil output, unique component names, valid reference scopes, and acyclic dependencies. Invoke is composable, can have downstream nodes, and can occur more than once. Handoff is the sole graph terminal and its complete result is the Flow output. Invalid graphs retain structured errors and defined diagnostic order. Each Flow that a Scope contains is validated with its parent, and its errors keep a path into that Flow. A canonical error path names the component; an authored path gives its index. A data definition cannot carry a field error to skip a check. Standalone Await and Timer reject Selection options. Await events use valid UTF-8. Nested Selection diagnostics use the failing child's source location.
- **kind:** ordering
- **status:** active

### jido.flow.I9 — Validation and inspection do not run Action work
- **scope:** `Jido.Flow.validate/1, Jido.Flow.dependencies/1, Jido.Flow.explain/1, Jido.Exec.compile/2`
- **must:** Structural validation, inspection, encoding, and compilation do not call Action run/2. Structural checks do not validate target callbacks; Exec compilation checks trusted targets. Trusted module, schema, and Flow builders can run during compilation. Preparation rejects provably invalid map output. Inspection reports known wait requirements and missing fields on closed result schemas without resolving dynamic output. Inspection permits paths through explicit Action output envelope fields.
- **kind:** functional
- **status:** active

### jido.flow.I10 — Semantic identity describes canonical graph data
- **scope:** `Jido.Flow.semantic_identity/1, Jido.Flow.explain/1, Jido.Flow.Codec`
- **must:** Equivalent canonical graphs have deterministic versioned identity independent of source order, descriptions, and component metadata. References and expressions remain distinct from literal maps. Codec round trips preserve identity. Identity does not identify deployed Action code.
- **kind:** functional
- **status:** active

### jido.flow.I11 — Extensions lower to supported declarations
- **scope:** `Jido.Flow.Extension, Jido.Flow.__using__/1`
- **must:** Configured compile-time extensions expand to ordinary Flow declarations and retain graph, inline Action, and source-location rules. Reject invalid or duplicate extension configuration. Data definitions and stored documents do not load extensions.
- **kind:** functional
- **status:** active

### jido.flow.I12 — Partial defaults retain the validation error boundary
- **scope:** `Jido.Flow.normalize_defaults/2, Jido.Flow.encode_defaults/2, Jido.Flow.decode_defaults/2`
- **must:** Validate supplied defaults against the selected Flow's object schema without requiring omitted fields. Schema-based atom restoration preserves valid enum arrays. Direct, nested, and union array inputs with improper lists return structured validation errors instead of raising during restoration. Reject a default when storage would change its type or value.
- **kind:** functional
- **status:** active

### jido.flow.I13 — Version two preserves portable Flow meaning
- **scope:** `Jido.Codec.encode/2, Jido.Codec.decode/2, Jido.Flow.Codec`
- **must:** Encode current supported components and values as deterministic JSON-compatible `vsn` 2 maps. Decode them to equivalent canonical Flow meaning. Reject other document `vsn` values and unregistered write values. Reject version 1 with an explicit Dispatch migration requirement. JSON byte order is not a stable storage promise.
- **kind:** persisted-format
- **status:** active

### jido.flow.I14 — Stored identifiers use the trusted Catalog
- **scope:** `Jido.Codec.encode/2, Jido.Codec.decode/2, Jido.Flow.Codec`
- **must:** Resolve stored Flow target, schema, and atom identifiers only through exact versioned registered Catalog entries. Flow owns target-shape and schema validation after lookup; execution owns callback validation. Reject versionless, unknown, or unsuitable references without running Action work.
- **kind:** security
- **status:** active

### jido.flow.I15 — Invalid stored data has bounded ordered diagnostics
- **scope:** `Jido.Codec.decode/2, Jido.Flow.Codec`
- **must:** Reject malformed fields, unknown keys, invalid UTF-8, unsupported tags, and documents over the stated depth, width, or total-node limits. Safety checks precede envelope checks. Decode returns the first error; diagnosis returns errors from the current phase with useful JSON paths and the same semantic field order as data definitions. Never return a partial Flow.
- **kind:** security
- **status:** active

### jido.flow.I16 — Builder defaults produce ordinary Flow data
- **scope:** `Jido.Flow.Builder`
- **must:** Turn a pipeline into the same validated Flow as the equivalent data definition. Preserve explicit parameters, collection references, dependencies and output. Pass updated items to the next Map over the same key. Reject unknown builder options. Return graph validation errors from build and raise them from build!.
- **kind:** functional
- **status:** active
