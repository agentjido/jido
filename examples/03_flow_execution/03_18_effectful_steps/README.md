# Synchronous I/O Steps

A Flow reads through a caller-supplied service and commits only its selected,
portable result.

## What you will learn

- How runtime clients pass through execution context.
- How an early guard can prevent external I/O.
- How output projection selects committed Agent state.
- How persistent Flows use portable service names in execution context.

## Read the code

Follow `fetch_record_signal/1` in the [test](effectful_steps_test.exs) to the
[Flow](effectful_steps.ex). The [read service](read_service.ex) supplies the
record for key `one`. Compare the restored answer and revision with the
candidate. The client stays in execution context.

## Run it

```sh
mix test.examples examples/03_flow_execution/03_18_effectful_steps --warnings-as-errors
```

Expected result: guarded work makes no service call, selected data persists,
and a committed result can satisfy a repeated request.

## Important behavior

The service call is synchronous Action work. A later validation failure cannot
undo it. Persistence enables Flow recovery, so its context must be portable.
The persistent test uses a named service and a request ID. The application must
recreate that service before recovery. Flows without persistence can use live
clients and references in context.

Only selected output becomes Agent state. Flow recovery records can also contain
portable context and intermediate service results. `Read` remains named because
its cache and I/O clauses are the subject of the lesson. Projection is inline
next to the Flow that uses it.

This folder keeps its original `effectful_steps` name, but the work is
synchronous I/O. Jido also uses “effects” for deferred Directives that run
after commit. The [Flow Directives lesson](../03_25_flow_directives/README.md)
teaches that separate contract.

## Limits

Use `exec_opts: [max_attempts: 2, backoff: :none]` for the local retry proof.
Only `:unavailable` is marked safe to retry. A successful retry repeats the
external read and commits Agent state once. Exhaustion preserves prior state.
These are execution retries in one Turn. They do not prove saved retry budgets
across a crash. External writes still need application idempotency.

Previous: [Sequential Flow](../03_17_sequential_flow/README.md) | Next: [Choice and Fallback](../03_19_conditional_routes/README.md)
