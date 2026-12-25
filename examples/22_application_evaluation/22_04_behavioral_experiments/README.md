# 22_04 Behavioral experiments

Two reviewers start with a vote to defer. When the build result
comes first, both switch to approve. When the rollback warning comes
first, neither switches. The two runs agree internally, but they
produce opposite decisions.

## Run it

```sh
mix test.examples examples/22_application_evaluation/22_04_behavioral_experiments --warnings-as-errors
```

Check the four measures. The cautious operations profile causes a
split. The model that invents claims produces two unsupported claims.
Each run consumes two logical calls.

## Read the code

Begin with the [control and variants](example_test.exs).
[Experiment.record/1](example.ex) runs the same two-seat Flow with a
different order, operations profile or offline model. Each `Ballot`
builds a prompt and asks for a typed answer. The scorer compares the
votes with the prior votes and the quoted claims with the trusted
source text. The `Jido.Plugin.InferenceBudget` run supplies the call count.
The standalone Flow passes the run context to each Action.
`Jido.Plugin.InferenceRecording.bind/3` adds a session and reviewer ID
to that context. Both Plugins run for each ballot.

The [replay test](example_test.exs) saves the control recording as JSON
and reads it back. `Experiment.replay/2` rebuilds each request. With the
original inputs, it returns the same scores and counts two logical calls.

| Change from the control | Replay result | Reason |
| --- | --- | --- |
| Put the warning first | `{:request_mismatch, [:messages]}` | Both reviewers see the statements in a different order. |
| Use the cautious operations profile | `{:request_mismatch, [:messages]}` | Only the operations reviewer gets a different prompt. |
| Select `offline:invent` | `{:request_mismatch, [:model]}` | The prompts stay the same, but the model changes. |

Each mismatch is the reason in an `{:error, reason}` result. To score a
changed input, use `Experiment.record/1` for that variant. Keep the
control recording for comparisons.

## Limits

The fixture deliberately favors the first speaker. These results test
the scoring rules. They give no estimate of bias in a real provider.
Agreement is a property of one round. The budget covers two calls and
the Flow deadline is five seconds. The caller keeps the synthetic
recording in memory. A real recording can contain private responses.

## Core Fit and Gaps

The application defines the experiment and the scorers. Jido supplies
the execution boundary, shared attempt count and strict request match.
Replay counts the same logical calls without contacting a provider.

Previous lesson [Trajectory and budgets](../22_03_trajectory_and_budgets/README.md)
