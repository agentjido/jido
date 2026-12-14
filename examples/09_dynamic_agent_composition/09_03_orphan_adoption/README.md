# 09_03 Process replacement

A stable Agent Address resolves a replacement process after abnormal process loss.

## What you will learn

- How logical Agent identity survives process replacement.
- How a Jido instance restores one activation from its durable record.
- Why replacement is not adoption or ownership transfer.

## Read the code

Follow `calculate/4` from the [test](orphan_adoption_test.exs) through
[StableReplacement](orphan_adoption.ex) to the [Worker](../support/worker.ex).
The Worker doubles 3. After replacement, the test uses the same Address
and reads 6 from the new process.

## Run it

```sh
mix test.examples examples/09_dynamic_agent_composition/09_03_orphan_adoption --warnings-as-errors
```

## Important behavior

This is process replacement, not adoption or ownership transfer. Jido core has
no current public API for dynamic child adoption or runtime ownership transfer.

## Limits

The replacement stays in one Jido instance. The example does not prove remote
failover, adoption, or transfer of process ownership.

Previous: [Correlated Requests](../09_02_correlated_requests/README.md) | Next: [Independent Agents](../09_04_independent_agents/README.md)
