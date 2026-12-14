# Nested Flow

A parent Flow runs the same typed child Flow twice and commits only the final
result.

## What you will learn

- How reusable child Flows keep separate result scopes.
- How caller context reaches nested Flows.
- How parent and child schemas fail at their own boundaries.

## Read the code

The [test](nested_flow_test.exs) passes `draft` to `draft_and_review_signal/1`.
Follow the two child calls in the [parent Flow](nested_flow.ex). Check the
final text `draft:writer:editor` and the shared request value. The root
revision increases once.

## Run it

```sh
mix test.examples examples/03_flow_execution/03_23_nested_flow --warnings-as-errors
```

Expected result: writer and editor results stay separate, context is shared,
and invalid parent or child input does not commit.

## Important behavior

The child operation is used only inside the child Flow, so it is inline and has
no explicit name. The parent uses the child module twice because the child Flow
is the reusable contract.

## Limits

The `request` context value is a small context-propagation example. It is not a
trace or persistence contract.

Previous: [Bounded Iteration](../03_22_bounded_iteration/README.md) | Next: [Executable Continuation](../03_24_executable_continuation/README.md)
