# 24_12 Offline coding agent

Change `Answer.value/0` from 41 to 42. Show the reviewer the change and
the file revision before the Agent can write. Recover the same request
after a restart.

## Run it

From the Jido project root, run the following command with the project
dependencies installed. The model runs offline without credentials.

```sh
mix test.examples examples/24_application_patterns/24_12_coding_agent --warnings-as-errors
```

The approved edit changes one file once. When another writer sets the
value to 83 during review, the edit returns `"conflict"` and 83 remains.
Denial skips the edit and lets the Agent read the instructions again.
Approval after the Turn deadline stops the request with `:limits`.

## Read the code

1. The [test host](example_test.exs) copies the [source](fixtures/answer.ex.txt)
   and [instructions](fixtures/README.md) to a new temporary project. It
   starts Jido with File persistence. It supplies the project path, the
   review destination and a [scripted inference client](support/script.ex).
2. In the [application](example.ex), `submit/3` sends the request to the
   Editor. Stock ReAct runs two reads in order. The client uses the source
   bytes and revision to request an edit followed by another read.
3. `proposal/3` matches the trusted `jido.ai.review.requested` Signal to
   the saved wait and checks the file revision. It shows the path, revision
   and diff. A host must authenticate the reviewer before it calls
   `decision/3`. The reply contains the decision identifiers and actor.
   The pending tool call supplies the replacement bytes.
4. `deliver/4` sends the approval or denial to the Agent Address with
   `resume_wait: {turn_id, wait_id}`. A wrong call ID leaves the wait open.
   After approval, the Edit Action checks the file again before writing.
5. `jido_react_context/2` walks the messages from newest to oldest. It
   keeps the latest read of each file and shortens older reads when their
   bodies exceed the 512-byte allowance. A successful edit replaces an
   earlier read with a short record. A conflict or denial keeps that read.
   Each result keeps its call ID. The test checks the actual model input,
   the complete source Thread, Action starts and both files.

## Limits

The test stops the instance and opens the same store to recover a pending
decision. The host retains the review and the registered destinations.
A late approval starts no Action or model call, even after recovery. After
the confirmed edit, the closed wait rejects a replay. The test stops the
runtime and removes the project and store.

The project permits two fixed paths and one controlled second writer.
The read and write are separate file operations. A writer that intervenes
between them could overwrite a change. The store and the file do not
commit together. This example cannot guarantee one write after a crash
during the edit. The read allowance does not limit the entire prompt.

## Core Fit and Gaps

ReAct owns ordering, review, refusal and time limits. AgentServer owns the
durable wait. The host owns access to the project, reviewer identity and
the proposed diff. Restarting the Agent does not send the review request
again. A host that can also restart must save the trusted proposal, its
match fields and its wait target before it presents the diff. Check that
the wait is still open before accepting a decision.

For concurrent writers, use storage that checks a
revision and writes in one operation. Reconcile unknown outcomes before
retrying an external write.

See [Bounded Continuation](../24_11_bounded_continuation/README.md) to reuse
a selected read in a later Turn.
