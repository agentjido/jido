# 15_08 Model defaults

Use a direct ReqLLM model name as a reasoning default. A request can replace
the default model without changing the Agent definition. Invalid non-string
model values fail preflight validation.

## What you will learn

- How model defaults stay in the Agent definition.
- How one request can select another valid model name.

## Read the code

Find the two defaults in the [Agent definitions](models.ex). In the
[test](model_helpers_test.exs), compare the model returned by
`FastAgent.preflight/1` for one override with the model from
`FastAgent.explain/0` after that request.

## Run it

```sh
mix test.examples examples/15_ai_agents/15_08_model_helpers --warnings-as-errors
```

Expected result: two defaults and one valid override normalize, while an
invalid model value fails preflight.

## Important behavior

Model selection data contains no provider credential.

## Limits

The example validates model selection data only. It does not resolve
credentials or call a provider.

Previous: [Core composition](../15_07_core_composition/README.md) | Next: [JSON Agent](../15_09_json_agent/README.md)
