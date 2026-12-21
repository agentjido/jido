# 0037 Make one typed model call from an Action

Status — Proposed. Reviewed 2026-12-21.

## Context

An Action can need a single typed answer. Building a reasoning Turn for
one call brings in conversation history, routing and tools that this
operation does not need. Handwritten adapters repeat schema conversion
and key validation.

## Decision

Keep this operation in the AI capability. [Jido.AI](../../lib/jido/ai.ex)
delegates to [StructuredOutput](../../lib/jido/ai/structured_output.ex).
Use the existing inference client, Context preparation, Joi conversion
and Usage accounting. Accept a per-operation function for offline tests.
Reject inference bindings until a callback can honor the binding.

A reasoning Agent can reuse a static JSON Schema module attribute with
`output_schema`. Normalize the keys once for preflight, request overrides,
the provider and the final output check. See the
[structured output example](../../examples/15_ai_agents/15_03_structured_output/README.md).

## Consequences

Flow and Agent execution gain no provider dependencies. A typed result
checks structure. Applications remain responsible for evidence, policy
and decisions. The [contract tests](../../test/jido/ai/model_execution/structured_output_test.exs)
cover strict validation and a request through the Ollama provider.
