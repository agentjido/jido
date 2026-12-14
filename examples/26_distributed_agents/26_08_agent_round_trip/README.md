# 26_08 Move an Agent to B and back

Run the same Jido version on two BEAM nodes. Move one durable Agent in a
dedicated namespace from A to B and back to A.

## What you will learn

- Keep one Address while the worker and deployment generation change.
- Resume an approval on B and read its saved result on A.
- Keep unrelated Agents available in separate namespaces on both nodes.

## Read the code

Start with the [home change](example.ex). Read the [tests](example_test.exs)
with the [counter](../support/counter.ex) and [approval desk](../support/approval_desk.ex).
The [peer controls](../support/peer_hosts.exs) stop the supervised instances.
The [Mnesia setup](../support/mnesia_hosts.exs) keeps the disk table on B.

In the first test, trace the same Address from A to B and back to A. The count
reaches 5. Compare the three activation IDs.

## Run it

`mix test.examples examples/26_distributed_agents/26_08_agent_round_trip --warnings-as-errors`

The counter reaches five across three activations. The approval desk keeps its
original Turn ID and records one approval. A refuses its first configuration.

## Important behavior

Stop both instances for the moving namespace and prevent automatic restart.
Change the home from A (one) to B (two), then to A (three). Check the
stored decision before starting each pair. An attempt to return to A (one)
fails with `{:error, :invalid_cluster_home}`. The test closes both peers
and uses a temporary directory for the database.

## Limits

The namespace stops briefly on each move. Every Agent in it moves together.
Both BEAM nodes stay up. A disconnected node is insufficient proof of a stop.
This example does not provide automatic takeover or a replicated disk.

## Core Fit and Gaps

Jido routes calls and restores state. The application must stop producers,
confirm shutdown and control restarts. A dedicated instance per movable Agent
adds supervision and configuration costs. The next example shows placement by Address in a shared namespace.
That profile does not move timers. See the [operations guide](../../../docs/guides/fixed-home-clustering.md).

[Previous](../26_07_native_ticket_recovery/README.md) · [Next](../26_09_distributed_waterpark/README.md)
