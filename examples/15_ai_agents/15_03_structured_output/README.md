# 15_03 Structured output

Convert one closed Joi object to JSON Schema. Pass the static `@answer_schema` attribute to ReAct as its `output_schema` default. The inference
request receives this schema. A valid structured model object becomes the
completed response output.

## What you will learn

- How structured output enters preflight and model request data.
- How the final model object is validated before use.

## Read the code

The [test](structured_output_test.exs) calls `preflight/1` with “Assess OTP”.
Compare the returned schema with [`answer_schema/0`](agent.ex).
The tests use [AIModel](../../../test/support/jido_examples/ai_model.ex) to supply a structured response.
Look for the same answer and confidence of 0.95 in `reply.data.output`.
The test also reads a literal default from a second Agent. It uses this
schema with the required boolean field `ready` for one request.
The test checks preflight and the outgoing request. The final guard accepts
`false` and rejects a reply that fits only the default schema.
The next request still uses the default.

## Run it

```sh
mix test.examples examples/15_ai_agents/15_03_structured_output --warnings-as-errors
```

Expected result: preflight contains the schema and the deterministic response
returns a validated object.

## Important behavior

The tests check the required fields, the confidence range and the outgoing schema. With retries disabled, an extra field blocks the answer even if a custom client accepts it.

## Limits

Schema validation checks the answer shape. The reader must still check its facts. The local client
does not call a provider.

Previous: [Action and Flow tools](../15_02_tool_flow/README.md) | Next: [Limits and tool policy](../15_04_controls/README.md)
