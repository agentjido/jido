# Run a Release Review

A build passed its tests. The rollback check is pending. Can the team
release it? Start with one typed decision. Then run a panel in which
each reviewer can read the same public discussion.

## Run one vote offline

Run these commands from the Jido checkout. The fixture requires no key,
server or network connection.

```sh
mix run examples/15_ai_agents/15_16_local_model_actions/demo.exs
mix test.examples examples/15_ai_agents/15_16_local_model_actions --warnings-as-errors
```

The runner prints `undecided` and a total of 14 tokens. Open the
[Vote Action](https://github.com/agentjido/jido/blob/main/examples/15_ai_agents/15_16_local_model_actions/example.ex).
It accepts a task, composes the user message and calls
`Jido.AI.generate_object/4` once. The Action receives the model and
options in execution context. The same Flow works with the fixture
and with Ollama.

Try the boundary directly in `iex -S mix` from the checkout.

```elixir
alias Jido.{AI, Joi}

decision = Joi.object(%{vote: Joi.enum(["approve", "defer", "undecided"])})
fixture = fn "offline:review", _context, schema, _opts ->
  %{"required" => ["vote"], "additionalProperties" => false} = schema
  {:ok, %{object: %{"vote" => "undecided"}, usage: %{input_tokens: 12, output_tokens: 2}}}
end

{:ok, prompt} = AI.Context.compose("Review the release")
{:ok, %{object: %{vote: "undecided"}, usage: %{total_tokens: 14}}} =
  AI.generate_object("offline:review", prompt, decision, generate_object: fixture)
```

Jido closes the Joi object and uses `Jido.Joi.to_json_schema/1` to
prepare the provider schema. It checks the reply against the wire
types and the original Joi constraints. A missing field, an unknown
vote or a malformed reply produces an error. Preserve that distinction
when counting votes. Treating a timeout as an undecided vote could
hide a missing reviewer.

Pass `context: context` from an Action to use the configured
[inference client](inference-clients.md) and shared budget. The
fixture above replaces only the object operation. For a reasoning
Agent, [set the static schema once](reasoning-flows-models-and-limits.md)
and use a request override when the task needs a different answer.

## Try a local model

This step uses local compute. Start Ollama separately. List the installed
models and choose a local tag. A catalog entry can indicate
[JSON Schema support](model-capabilities.md). Missing catalog data
leaves support unknown. Test a single structured call before starting
a panel.

```sh
ollama list
mix run examples/15_ai_agents/15_16_local_model_actions/demo.exs --ollama lfm3:latest
```

Replace `lfm3:latest` with an installed tag if needed. The runner sends
the same task to `http://127.0.0.1:11434/v1` through ReqLLM. It uses
one worker, zero provider retries, at most 128 output tokens, a
90-second receive timeout and a 95-second Flow deadline. It does not
install a model or manage the server. A local vote can differ from
the fixture.

| Symptom | Check |
| --- | --- |
| The client cannot connect | Run `curl --fail http://127.0.0.1:11434/api/tags`. Check the server and port before changing the Flow. |
| Model missing or format rejected | Match the exact tag from `ollama list`. Check the provider's structured output support. Try a known compatible local model. |
| `:invalid_answer` | Inspect the required keys, enum and output limit. Check for truncated output with synthetic data. |
| `:timeout` | Test one request. Check model load time and reduce concurrent work. |
| Budget stop | Inspect the run report before another call. A permitted retry consumes another attempt. |

The Action groups other provider failures under `:provider_error`.
Check the server and tag separately. Keep raw requests and model
responses out of application logs.

## Trace one decision

```sh
mix run examples/15_ai_agents/15_16_local_model_actions/demo.exs --trace
mix run examples/15_ai_agents/15_16_local_model_actions/demo.exs --trace-timeout
```

The second command simulates a timeout and exits with status 1.
Follow the [trace code](https://github.com/agentjido/jido/blob/main/examples/15_ai_agents/15_16_local_model_actions/decision_trace.ex).

1. The Agent receives `release.decide`. Its route selects the vote Flow.
2. The handler selects `[:jido, :action, :start]` and the matching
   `:stop` by Agent and Action. Match the attempt ID and the `vote`
   node path. This ID identifies the Action attempt. The budget can
   stop the attempt before the client receives a request.
3. On success the returned Agent holds the vote and usage. The runner
   reads total tokens from that state. The span contains neither the
   prompt nor the ballot.
4. A returned error ends the span with `outcome: :error`. Inspect
   the step and the decision error. A stopped worker can leave a start
   without a stop. Check the execution deadline in that case.

The example detaches the handler and deletes the temporary event table.
Keep a production handler short. Export only the fields you need.

### Why three preparations produce two calls

Run the same vote for three reviewers with a shared limit of two calls.

```sh
mix run examples/15_ai_agents/15_16_local_model_actions/demo.exs --trace-budget
```

| Trace field | Value | What it counts |
| --- | --- | --- |
| `preparations` | 3 | Each Vote Action emits the application event `[:release_review, :context, :composed]` after it composes the task. |
| `provider_attempts` | 2 | The [budget](budgets-and-usage.md) admits two requests. The [scripted client](https://github.com/agentjido/jido/blob/main/examples/support/scripted_object.ex) checks the actual count. |
| `outcomes` | `[:voted, :voted, :budget]` | The third reviewer has no ballot. |
| `stop_reason` | `:model_calls` | Both permits were already in use or spent. Keeping any work from the stopped request does not change that outcome. |

The first run has no usage report. The second reports zero input tokens,
zero output tokens and zero cost. Check for `:unknown` in the first
summary and `0` in the second. This example displays a token total only
when every answer reports both counts. It checks cost separately. Never
infer a measurement from a zero in the normalized counters alone.

The application event contains a count and Agent ID. The trace omits
prompts and answers. Only the test fixture captures requests in memory.
Use synthetic messages when you [record and replay](inference-clients.md).

## Run the panel

```sh
mix test.examples examples/23_collaborative_agent_systems/23_07_peer_deliberation --warnings-as-errors
```

Use the [peer deliberation lesson](https://github.com/agentjido/jido/blob/main/examples/23_collaborative_agent_systems/23_07_peer_deliberation/README.md)
to follow two deterministic rounds. This lesson isolates coordination
from inference. The application sets the quorum, voting rule and
attempt limits.

- [Reduce](../flows/flow-collections.md) appends one statement at a
  time. For immediate belief changes, run a child Flow for each turn.
  It updates the roster before the next speaker reads it.
- Map runs the same vote Action for each reviewer. Keep successful
  ballots by ID and handle failures with `:collect_errors`. Use
  Parallel for different independent tasks, such as checking the
  build and the rollback plan.
- [Iterate](../flows/flow-iterate-state.md) runs the round Flow while
  the panel is open. Stop on agreement or a missing vote. A complete
  split at the limit means no consensus.

Use `Jido.Agent.cmd/3` when the caller owns each Agent value. Keep
the returned Agent for the next turn. Use `Jido.AgentServer` for a
hosted participant that accepts independent Signals and owns its live
state. The Flow can still own the discussion order.

When the panel cites evidence, check each quote against the text the
reviewer received. The [evidence lesson](https://github.com/agentjido/jido/blob/main/examples/20_context_and_memory_flows/20_06_evidence_and_beliefs/README.md)
shows how to keep a citation for an inference without accepting the
inference as a fact. For ordered turns inside a round, inspect the
[nested Flow bodies](../flow-data/authoring-runtime-data.md#inspect-a-loop-inside-another-loop).

Before increasing concurrency, compare
[update schedules](https://github.com/agentjido/jido/blob/main/examples/18_model_resilience/18_04_shared_budget/README.md).
A five-person panel can use 35 calls per round with one update per
reviewer after each statement. A [shared limit](budgets-and-usage.md)
reserves each call. Token and cost totals arrive after completion.

## Check a recorded vote after an input changes

Run the [offline experiment](https://github.com/agentjido/jido/blob/main/examples/22_application_evaluation/22_04_behavioral_experiments/README.md)
with two reviewers and a shared budget of two calls.

```sh
mix test.examples examples/22_application_evaluation/22_04_behavioral_experiments --warnings-as-errors
```

Replay the original review to reproduce its scores. Change only the
operations profile and the prompt changes for one voter. Replay rejects
the review with a `:messages` mismatch. Change only the model and the
mismatch is `:model`. Record each variant separately to compare its
votes and check its claims against the evidence.
