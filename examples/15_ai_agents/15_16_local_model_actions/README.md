# 15_16 Local model Actions

A release reviewer can vote to approve, defer or remain undecided.
An undecided answer is a valid vote. A timeout leaves the decision
open.

## Run it

```sh
mix test.examples examples/15_ai_agents/15_16_local_model_actions --warnings-as-errors
```

```sh
mix run examples/15_ai_agents/15_16_local_model_actions/demo.exs
```

The offline runner prints `undecided` and a total of 14 tokens.
It needs no credentials or server.

For an optional local call, start Ollama on `127.0.0.1:11434` and select
an installed model that supports JSON Schema. Substitute a model tag
from `ollama list` if necessary.

```sh
mix run examples/15_ai_agents/15_16_local_model_actions/demo.exs --ollama lfm3:latest
```

The vote and usage can vary. The command uses local compute. It does
not install a model or stop the user's server.

## Read the code

The [runner](demo.exs) selects a client. Follow
[LocalVote.review/2](example.ex) through the one-step Flow to the
`Vote` Action. It builds a task context and calls
`Jido.AI.generate_object/4`. The same Joi enum constrains the provider
request and the returned vote. The [offline tests](example_test.exs)
check the actual request schema, normalized usage and four failure
cases.

## Limits

The call uses one worker, zero provider retries, a 128-token output
limit for Ollama and a 90-second receive timeout. The Flow deadline
is 95 seconds. The runner exits with an error if no decision arrives.
It prints only the failing step and the error category. An offline
reply cannot prove a model's structured output support.

## Core Fit and Gaps

The application owns the vote choices and error policy. The client
handles the transport. Changing the client leaves the Flow, Action
and Joi definition in place.

Previous lesson [Browser release notes](../15_15_browser_release_notes/README.md)
