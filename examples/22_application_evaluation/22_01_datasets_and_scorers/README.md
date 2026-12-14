# 22_01 Datasets and deterministic scorers

This example loads named JSON cases and scores exact output, status, citation,
and refusal behavior through a normal one-step Flow.

## What you will learn

- How fixture cases keep expected and actual application results together.
- How deterministic scorers produce visible checks and one aggregate score.
- How refusal and guardrail cases belong in the same regression dataset.

## Read the code

Start with the two records in [cases.json](fixtures/cases.json). Follow
`Jido.Exec.run` in the [test](evaluate_case_test.exs) to the
[Flow](evaluate_case.ex). It requires both `actual` and `expected` before
`Score` compares them. An empty case returns a validation error. A valid
case with the wrong answer returns the failed checks.

## Run it

`mix test.examples examples/22_application_evaluation/22_01_datasets_and_scorers --warnings-as-errors`

Expected result: the cited-answer and policy-refusal cases pass. A changed
answer fails exact-output and citation checks.

## Important behavior

The dataset is offline, versioned with the code, and repeatable. A single
Action is lowered to the same canonical execution model as a one-step Flow.
Each check remains visible instead of hiding behind one score.

## Limits

Exact matching does not measure semantic correctness, tone, or source support.
The aggregate score gives equal weight to all four checks.

## Core Fit and Gaps

The Flow uses `Map.put/3` to add the citation field before it builds the
schema. See [EX-017](../../core_gaps.md#ex-017-extend-an-object-with-string-keys)
for the limit on string keys in `Jido.Joi.extend/2`.

[Next: Offline model judge](../22_02_offline_model_judge/README.md)
