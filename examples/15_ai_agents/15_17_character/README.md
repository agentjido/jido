# 15_17 Send an approved Character profile

Ask Ada “What changed?” The offline client shows the profile that reached
the model. It contains “Research scientist” and excludes “private draft”.

## Run it

Run `mix deps.get` once. Run the offline example from the repository root.

```sh
mix test.examples examples/15_ai_agents/15_17_character --warnings-as-errors
```

## Read the code

[The test](example_test.exs) gives the [Researcher](example.ex) a private
note with an authorized `jido.character.update` Signal. The next
`jido.ai.request` uses the approved fields from the committed Character.
[ProfileClient](support/profile_client.ex) checks the order of the messages
and uses the [offline client](../../support/offline_inference_client.ex)
to return the profile for inspection.

## Limits

A change without host permission fails. The Agent allows one model call
and no retries. Use the profile client only with test data. It echoes
the profile into the reply. This test checks request construction and
makes no claim about a live model's answers.

[Previous lesson](../15_16_local_model_actions/README.md) ·
[Keep a Character across checkpoints](../../11_built_in_capabilities/11_18_character/README.md)
