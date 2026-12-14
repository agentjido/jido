# 09_02 Correlated requests

A coordinator Agent records pending work and accepts only a matching result
from an independently addressed worker.

## What you will learn

- How coordinator and worker use separate Turns and commits.
- How stable request IDs reject stale, duplicate, or unrelated results.

## Read the code

Start at `CorrelatedRequests.run/5` in the
[test](correlated_requests_test.exs). The [coordinator](correlated_requests.ex)
sends 7 to the [worker](../support/worker.ex). Check that the completed result
is 14 and still has ID `request-1`.

## Run it

```sh
mix test.examples examples/09_dynamic_agent_composition/09_02_correlated_requests --warnings-as-errors
```

Expected result: the request commits as waiting, the child returns twice the
input, and the parent commits the correlated result.

## Important behavior

The coordinator and worker have stable Addresses and separate canonical
state. A result with the wrong correlation fields does not change the
coordinator commit.

## Limits

This example handles one pending request. It does not define a queue, retry
policy, or durable request ledger.

[Previous: Logical Agent lifecycle](../09_01_child_lifecycle/README.md) |
[Next: Process replacement](../09_03_orphan_adoption/README.md)
