# 15_10 Capability Preflight

An application-owned model profile blocks an incompatible request before one
offline inference call.

## What you will learn

- How to express model requirements as normal Flow input.
- How a validation Action prevents later model work.
- Why provider capability metadata and fallback compatibility need an
  application policy.

## Read the code

Compare the two profiles in the [test](capability_preflight_test.exs). In the
[Flow](capability_preflight.ex), the [Check Action](capability_actions.ex)
verifies required capabilities before inference. The first request reaches the
[offline client](../../support/offline_inference_client.ex). The second fails
at preflight.

## Run it

`mix test.examples examples/15_ai_agents/15_10_capability_preflight --warnings-as-errors`

Expected result: a text-and-image profile reaches the offline model. A
text-only profile fails before inference.

## Important behavior

The application owns the profile used for selection. The selected
`Jido.AI.InferenceClient` owns execution. This lesson does not assume that one
provider capability vocabulary applies to every provider.

## Limits

The profile is a local fixture. It does not refresh a provider catalog or prove
that a live model still matches its published capabilities.

## Core Fit and Gaps

Normal Actions and Flow dependencies provide a clear preflight boundary. Jido
core does not expose one canonical cross-provider model-capability API. That is
currently an application or model-catalog concern.

Previous: [JSON Agent](../15_09_json_agent/README.md) |
Next: [Multimodal Content](../15_11_multimodal_content/README.md)
