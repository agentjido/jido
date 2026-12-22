# 20_05 Long-running ReAct Agent

Run one durable Agent across a long conversation. Keep the full committed
transcript in a local DETS database. Send ReAct only a bounded Session, with an
optional summary of older Turns. The final Turn reads Turn 1 with a tool.

Open the [long-running conversation Livebook](../../../guides/ai/long-running-conversations.livemd)
to compact only Turn 1, keep recent exchanges, and read the original text
after an Agent restart. The short exercise runs 12 Turns. Change one setting
to run 1,000.

## What you will learn

- Store each reply's `session_entries` in a database by Turn number and ID.
- Keep recent messages and request outcomes together. Keep attempt and review
  records in the archive.
- Choose when to trim, summarize with a model, or compact a range by hand.
  Keep the source range. Give ReAct a tool that can page through old messages, including tool
  calls and results.
- Recover a committed reply when its caller stops before writing the archive
  or acknowledging the result.

## Read the code

Start with eight Turns in the [demo](demo.exs). Find the request to recall Turn
1. Compare the tool output with the recent messages. The
[tests](long_running_test.exs) also check what survives archival.

1. [Agent and application](long_running.ex) builds the bounded Session,
   submits the Turn, and reconciles the reply.
2. [Transcript](transcript.ex) saves the full Turn entries, pending Turn ID,
   and summary in a local database.
3. [Recall tool](recall_turn.ex) reads archived message pages from the same
   database. [Offline client](support/offline_client.ex) scripts the model
   calls and summary.
4. [Offline conversation](offline_conversation.ex) opens the database and
   Agent, runs your function, and closes both. Use `:new` once, then
   `:resume` with the same directory.

## Run it

From the repository root, run the integration tests.

```sh
mix test.examples examples/20_context_and_memory_flows/20_05_long_running_agent --warnings-as-errors
```

Run deterministic trimming with a short conversation.

```sh
mix run examples/20_context_and_memory_flows/20_05_long_running_agent/demo.exs --turns 8
```

Run 1,000 Turns with model-assisted compaction. Give `--directory` a new
directory to keep the database and Agent checkpoint after the run.

```sh
mix run examples/20_context_and_memory_flows/20_05_long_running_agent/demo.exs --turns 1000 --compaction model
```

Run the manual policy and request prompt caching. Choose a new directory.
The last Turn makes two model calls. Both report a cache request and zero
cached tokens with the offline client.

```sh
mix run examples/20_context_and_memory_flows/20_05_long_running_agent/demo.exs --turns 1000 --compaction manual --prompt-cache --directory ./tmp/first-decision
```

The runner reports progress every 100 Turns. At the end, it checks the
archive count, the Agent revision, and the recall tool result. It also checks
that the original Turn 1 message has left the recent window. Without
`--directory`, the runner removes the temporary database and checkpoint.

## Choose the compaction boundary

A rolling window drops the oldest Turn as each new Turn arrives. This can
change the first history message on every call. To keep more of the prompt
stable, let new messages accumulate and compact several Turns together.
The CLI example saves the first observation in a short note every four
Turns. The Livebook keeps two recent Turns after each batch and uses a
six-Turn window.

Choose `:manual` and call the example's `LongRunning.compact/3` between
requests. Pass the last source Turn and a function. This example keeps
a reviewed decision from the first Turn and discards incidental text from
the active history.

```elixir
app = Map.merge(app, %{compaction: :manual, prompt_cache: %{enabled: true}})

:ok =
  LongRunning.compact(app, 1, fn
    %{through: 0}, [%{status: :completed, messages: [%{"content" => "Export CSV." <> _} | _]}] ->
      {:ok, "Turn 1 decision — export CSV."}

    _, _ ->
      {:error, :review_required}
  end)

{:ok, session} = LongRunning.window(app)
{:ok, preview} = Jido.AI.Thread.Projection.explain(session, %{max_messages: 32, max_bytes: 20_000})
```

The first range starts at Turn 1. Later ranges start after the previous
summary. Each source row contains `turn`, `status` and `messages`. Failed
and blocked rows have no messages in the callback. The application keeps
the original rows and saves one replacement summary. The source boundary
stays on disk. If your callback keeps the same text, advancing the boundary
leaves the visible note unchanged. The next window
starts **after** the last summarized Turn. It never adds those same
exchanges a second time.

- Use batches of one to four Turns. Input including the previous summary
  must fit in 16,000 JSON bytes. Return up to 768 bytes of nonempty UTF-8.
- Return `{:error, reason}` to decline a change. Stop admissions if review
  is mandatory. An in-flight Turn, a stale revision or an oversized
  candidate Session prevents the update. Re-read the state before retrying.
- A callback runs in the caller. Give external work a timeout and make it
  safe to repeat. A callback can finish before a concurrent update makes
  its result stale. No function is stored in the Agent or the transcript.

## Check prompt caching

Set `app.model`, `app.prompt_cache` and, if necessary, `app.options` for
the selected provider. The example passes them to the Agent request.
Keep credentials out of all three. Use a unique opaque Session ID in an application.
The offline runner uses a fixed ID inside an isolated directory.

Call `LongRunning.cache_report(record)` on a returned or archived Turn.
Inspect each model attempt, including calls after tool results. The
`requested` flag records the policy. A positive `read_tokens` count gives
evidence of reuse. A stable key does not guarantee a hit. Missing counts
normalize to zero. See [Configure ReqLLM](../../../guides/ai/req-llm-configuration.livemd#turn-on-prompt-caching)
for provider options and sample counters.

## Important behavior

- **Deterministic compaction.** Select up to four recent complete Turns under
  a 12 KB encoded window budget. Keep each selected Turn's messages and
  outcomes as a group. A Session over the budget returns
  `{:error, {:session_too_large, actual, limit}}` before submission.
  For deterministic selection by model limits alone, set `app.window`
  to `%{max_messages: 64, max_bytes: 200_000, max_session_bytes: 524_288}`.
  The optional model summary uses the fixed four-Turn policy.
- **Model compaction.** Between Turns, send the previous summary and up to
  four newly expired Turns to a separate inference call. Cap its input and
  output. Store the replacement summary with the last source Turn number.
  A failed call keeps the last saved summary. Core ReAct still uses the
  deterministic window. The summary is conversation data. To use a real
  model in your application, set the model and inference client in
  `app.compaction`. The included runner uses the offline client in all three modes.
- **Recall.** `recall_turn` accepts a Turn number, message number, and byte
  offset. Follow `next_offset` to read the next page and `next_message` to
  move to the next message. The archive API returns the complete Turn
  entries with their original IDs and payloads. Use the archived Turn number
  for recall. A rebuilt window assigns its own sequence numbers.
- **Recovery.** The application saves the pending Turn ID before submission.
  It writes the terminal reply to the archive before acknowledging it. A
  repeat archive write for the same data is safe. If the Turn's outcome is
  unknown, recovery reports the pending ID for reconciliation.
  A fresh VM loads the trusted modules that define the reply keys before
  safe term decoding. Applications with custom replies must load the
  corresponding modules in their release.
- **Tool review.** Set `review_tools: true` on the example application map
  and use `submit/2`. Keep the reservation while approval is pending.
  After a decision, `recover/1` uses the original chain ID to retrieve
  the successor result. The row keeps both IDs. Acknowledgement uses
  only the terminal Turn ID.

## Limits

Use one durable Agent address per conversation and one local BEAM per
database. Bind the database to the full address, including the tenant
partition. The local lock serializes reservations. Each synced row links
to the previous completed request. This skips failed and blocked replies
without scanning the archive.

Start with a new file. Earlier demo files have no address binding or
index. Opening one returns `:unbound_archive`. Keep the old reader to
export those files. Jido Agent checkpoints use the same format as before.

DETS stands in for an application database. The offline model measures local
execution and storage. Provider latency, summary quality, and provider token
counts require separate checks. The default 12 KB budget bounds the supplied history
and summary. New input, tool output, and the rest of the Flow payload need
their own budgets.

The fixture does one model call per ordinary Turn. The final Turn also runs
the recall tool and a second model call. Tool work with side effects needs
its own idempotency and reconciliation. The demo leaves failed or unresolved
Turns pending for inspection.

## Core Fit and Gaps

- **Application code.** The transcript, size budget, compaction policy, and
  recall authorization belong to the application. The manual reducer is
  an example function. The SDK supplies `Projection.window/2` and the
  inference client boundary. A shared database needs
  transactional reservation and an Agent or tenant key.
- **Candidate Jido core change.** A caller can retain an exact terminal
  result and acknowledge it after persistence. Acknowledgement currently
  stops and restores a resident Agent. This cost applies to every Turn in
  this example.
- **Core API.** `Projection.window/2` selects whole completed replies.
  See the [adoption and rollback guide](../../../guides/ai/thread-projection.md#adoption-and-rollback).

[Previous example](../20_04_session_rollover/README.md)

Next lesson [Evidence and evolving beliefs](../20_06_evidence_and_beliefs/README.md)
