# ADR 0035: Build Flow data with ordinary functions

- Status: Proposed
- Date: 2026-12-20

## Context

An application can choose steps at run time or reuse the first part of a
Flow. With raw data definitions it must write the references between each
pair of steps and supply a final output. A module DSL fixes the declarations
at compile time.

## Decision

Put an immutable builder in the definitions layer. Each operation adds one
data declaration. At build time, materialize the references and output and
use the existing Flow constructor. Keep the module DSL as the owner of
inline code and extensions. Keep execution, storage and graph checks in
their current owners.

## Consequences

Applications can use ordinary Elixir functions to assemble the same Flow
that other authoring forms produce. The builder adds defaults that depend
on the preceding component. A repeated collection key after Map consumes
the updated items. An explicit input reference always selects the original
items. Show both forms in the guide and compare all component kinds with
the DSL and the stored form in the authoring suite.

## References

- [Flow builder](../../lib/jido/flow/builder.ex)
- [Runtime data guide](../../guides/flow-data/authoring-runtime-data.md)
- [Authoring equivalence test](../../test/authoring/flow_builder_test.exs)
