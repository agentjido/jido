# 00_05 Hosted Agent

Submit 12,500 cents. Compare the result of a direct call with the state
that AgentServer commits at revision 1.

## Run it

```sh
mix test.examples examples/00_start_here/00_05_hosted_agent --warnings-as-errors --trace
```

## Read the code

1. In the [first test](hosted_agent_test.exs), `submit_signal/1` builds the
   request. The `as: :submit` route in [HostedExpense](hosted_agent.ex)
   generates that function.
2. Find `HostedExpense.Triage` in the same file. Its `triage` step selects
   `:automatic` below 50,000 cents and `:manual` at or above that amount.
3. The test sends the same Signal twice. `Jido.Agent.cmd/3` returns a
   candidate. `AgentServer.call/2` runs the hosted Turn. The snapshot must
   contain the same Agent as the candidate.
4. The second test sends an empty report ID and zero cents. The Turn fails
   and the snapshot stays unchanged.

In the [Example Explorer](../../README.md#optional-example-explorer), submit
50000 and then 0. Check that the second request keeps the first revision.

## Limits

The test starts a fresh instance for each case. The Agent has no persistent
store. Its state lasts only as long as the process.

[Previous: Routed Agent](../00_04_routed_agent/README.md) |
[Next: Runtime inspection](../00_06_runtime_inspection/README.md)
