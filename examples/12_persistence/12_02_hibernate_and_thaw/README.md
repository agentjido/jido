# 12_02 Hibernate And Thaw

Hibernation saves an idle Agent and stops its process. Thaw starts a new process from the required record.

## What you will learn

- How to hibernate a persistent Agent.
- How `Jido.thaw/4` requires saved state and restores its revision.
- How `attach`, `detach`, and `touch` control idle hibernation through a stable
  Agent Address.

## Read the code

Follow the Address across two calls to `Jido.activate_agent/2` in the
[test](hibernate_and_thaw_test.exs). The [counter](hibernate_and_thaw.ex)
retains count 4 at revision 1. Compare the activation IDs to see what changed.

## Run it

`mix test.examples examples/12_persistence/12_02_hibernate_and_thaw --warnings-as-errors`

Expected result: the old process stops, the new process has the saved count and
revision, and a missing required record does not start an Agent. An attachment
blocks idle hibernation. Detach and touch control the timer, then thaw restores
the revision-zero record after idle shutdown.

## Important behavior

Hibernation needs configured persistence. Without it, the call returns
`:persistence_not_configured` and the Agent stays live. Attachments are local
runtime ownership controls; they are not stored in the checkpoint.

## Limits

Hibernate and thaw do not provide cluster ownership or a writer lease.

Previous: [Persistent Agent](../12_01_persistent_agent/README.md) | Next: [Portable Checkpoint](../12_03_portable_checkpoint/README.md)
