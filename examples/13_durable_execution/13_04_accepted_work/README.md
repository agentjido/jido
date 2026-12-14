# 13_04 Accepted Work

A member in a declared static topology runs one Flow as a durable Agent Turn.

## What you will learn

- A Flow Signal is accepted before its first Action runs.
- A successful call returns a committed `TurnResult`.
- Agent state is read from `Jido.AgentServer.snapshot/2`.
- Worker recovery restores the saved member state without another Turn.

## Read the code

The [test](accepted_work_test.exs) sends a topic with spaces around `OTP`.
Follow the [member Flow](accepted_work.ex) to the stored text `Report: OTP`.
Compare the member ID and Agent value before and after the root restarts.
The restored member still has the report.

## Core result

```elixir
{:ok, request} =
  Jido.Examples.Durable.AcceptedWork.request_signal(%{topic: "OTP"})

{:ok, %Jido.AgentServer.TurnResult{status: :committed} = result} =
  Jido.AgentServer.call(member_server, request)

snapshot = Jido.AgentServer.snapshot(member_server)
snapshot.agent.state # %{report: "Report: OTP"}
result.agent_address.id == snapshot.agent.id
```

## Important behavior

The topology member handle in the behavior test comes from test-only OTP
inspection. It is not a public AgentServer member API. Application code should
address independent durable Agents with stable `Jido.Agent.Address` values.

## Run it

```sh
mix test.examples examples/13_durable_execution/13_04_accepted_work --warnings-as-errors
```

## Limits

Repeated Signals start new Turns. Static topology does not create an atomic
family save. External effects still need idempotency.

[Previous: VM Recovery](../13_03_vm_recovery/README.md) |
[Next: Saved Completion](../13_05_saved_completion/README.md)
