# 13_06 Durable Approval Agent

One approval Flow releases its Runic worker while it waits. The durable Agent
can passivate. A later `Jido.Signal` reactivates the same logical Agent and
resumes the same Turn.

## What you will learn

- Use `selection`, `await`, and `timer` inside one Flow.
- Address a durable Agent with `Jido.Agent.Address`.
- Receive `status: :waiting` and portable waits in a `TurnResult`.
- Resume the Flow by sending a matching Signal through the same Address.

## Read the code

Start with `report-1` in the [test](durable_wait_test.exs). Follow the approval
wait in the [Flow](durable_wait.ex). A different request ID produces
`:wait_not_matched`. When the right approval arrives, compare the Turn ID and
activation ID with the original ones.

## Run it

`mix test.examples examples/13_durable_execution/13_06_durable_wait --warnings-as-errors`

Expected result: the Agent passivates while waiting, reactivates through its
stable Address, and completes once after the same approval Signal is sent twice.

## Core shape

```elixir
address = Jido.Agent.Address.new!(namespace: "my-app", id: "approval")
{:ok, ^address} = Jido.create_agent(MyJido, address, DurableWait)

{:ok, request} = DurableWait.request_signal(%{request_id: "report-1"})

{:ok, %Jido.AgentServer.TurnResult{
  status: :waiting,
  turn_id: turn_id,
  waits: [wait | _]
}} = Jido.call(MyJido, address, request)

{:ok, approval} =
  DurableWait.resolve_signal(%{request_id: "report-1", decision: :approve})

{:ok, %Jido.AgentServer.TurnResult{status: :committed, turn_id: ^turn_id}} =
  Jido.call(MyJido, address, approval)
```

The caller does not use a separate wait-delivery API. Normal Signal delivery
through the stable Address matches the saved wait. A wrong request ID returns
`{:error, :wait_not_matched}`.

## Important behavior

The waiting Agent can be logically alive and passivated at the same time. The
Instance owns persistence and activation. The saved Flow keeps its Turn ID,
wait identity, and absolute deadline. Confirmed Actions do not run again.

An exact Signal retry is inert and returns the saved result. A conflicting
reuse of the same Signal ID is rejected. Only explicit deletion ends the
logical Agent lifetime.

## Limits

The example uses a file store because ETS does not survive a BEAM restart.
External Action side effects still need their own idempotency policy.

## Core Fit and Gaps

The public Agent Address, durable wait, passivation, activation, and Signal retry
contracts compose without a private runtime operation.

- Logical owner: the stable approval Agent Address.
- Process owner: the current AgentServer activation.
- Canonical state owner: the persisted approval Agent record.
- Commit point: the final Agent state and Flow completion commit together.
- Persisted data: Agent state, Turn ID, Flow progress, wait, and deadline.
- Retry boundary: normal Signal delivery through the stable Agent Address.
- Idempotency rule: an exact Signal ID retry returns the saved result; a
  conflicting reuse is rejected.
- Injected failure: idle passivation removes the process while the Flow waits.
- Recovery result: a new activation resumes the same Turn and commits once.
- Limits and non-guarantees: an external effect still needs its own stable
  operation ID and reconciliation policy.

[Previous: Saved Completion](../13_05_saved_completion/README.md) |
[Next: External Uncertainty](../13_07_external_uncertainty/README.md)
