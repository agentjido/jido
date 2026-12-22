# 02_09 Build a Flow with pipes

Lee found that a design is fast. Sam found that it is accessible. Each
juror needs the other finding to approve the design. Together they return
`:approved`. Lee alone returns `:no_consensus`.

## Run it

From the repository root, run this offline test.

```sh
mix test.examples examples/02_flow_authoring/02_09_functional_builder --warnings-as-errors
```

Check that both votes appear in input order and that Lee votes
`:undecided` when Sam is absent.

## Read the code

The [test](deliberation_test.exs) calls [Deliberation.build/0](deliberation.ex)
once for each case. It passes the resulting Flow and juror records to
`Jido.Exec.run/2`.

1. `reduce` gives each juror the findings so far in `:acc`.
2. The first `map` passes the complete discussion as `:shared` with each original juror.
3. The next `map` takes each updated belief as `:item`. The option
   `shared: Ref.result(:discussion)` also supplies all findings. If anyone
   reports `"blocked"`, everyone votes `:undecided`. To select the original
   list, use `over: Ref.input(:jurors)`. Use `:params` alone for custom bindings.
4. The last `step` receives `%{votes: votes}` and returns the decision and votes.

The test checks the dependency graph before execution. All four stages use
ordinary Jido Actions. The explicit output selects the last result, which is
also the builder default.

## Limits

The input schema rejects empty juries and more than twelve jurors before
the first Action runs. The example uses fixed findings and one round.
It does not start Agent processes or call a model.

[Previous: Compiled Program](../02_08_compiled_program/README.md) |
[Next: Flow Execution](../../03_flow_execution/README.md)
