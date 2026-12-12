# Thread Projection

`Jido.AI.Thread.Projection` decides which Thread entries become model messages. This guide explains the rules, shows how to ask why a message was left out, and shows how to size the history window. Read it when the model does not see something you expected, or sees too much.

## What can enter a model request

The Thread stores everything a request did. A projection selects from it in four steps:

1. Keep `:ai_message` entries. Observations such as `:ai_model_attempt`, `:ai_tool_attempt`, `:ai_review`, and `:ai_request_outcome` never reach a model.
2. Drop messages whose request ended without `:completed`. A message with a `run_id` is matched to that run's `:ai_request_outcome` entry. A run with no outcome yet stays eligible, which is how the current request sees its own messages.
3. Drop incomplete tool exchanges. An assistant tool request stays only when every tool call has one matching tool result.
4. Keep whole conversation turns, newest first, until the next older turn would exceed the window.

A turn starts at a user message. The newest turn is always kept, even when it alone is over the limit. The stored Thread does not change.

## Build a Session by hand

`Jido.AI.Thread.Projection.append/4` adds a message. `Jido.AI.Thread.Projection.observe/5` adds an observation. Reasoning Flows call these for you, and you can call them to seed history.

```elixir
alias Jido.AI.Thread.Projection

session = Jido.Session.new(id: "session:order-5512", now: 1_000)
completed = %{run_id: "run-1", request_id: "request-1"}
blocked = %{run_id: "run-2", request_id: "request-2"}

{:ok, session} = Projection.append(session, %{role: :user, content: "Where is order 5512?"}, completed, 1_001)
{:ok, session} = Projection.append(session, %{role: :assistant, content: "It ships Friday."}, completed, 1_002)
session = Projection.observe(session, :ai_request_outcome, %{status: :completed}, completed, 1_003)

{:ok, session} = Projection.append(session, %{role: :user, content: "Cancel every order."}, blocked, 1_004)
session = Projection.observe(session, :ai_request_outcome, %{status: :blocked}, blocked, 1_005)

{:ok, messages} = Projection.messages(session)

[%{role: :user, content: "Where is order 5512?"}, %{role: :assistant, content: "It ships Friday."}] =
  Enum.map(messages, &Map.take(&1, [:role, :content]))

5 = session.thread.rev
```

The Thread has 5 entries. The projection has 2 messages.

## Ask why a message was excluded

`Jido.AI.Thread.Projection.explain/2` returns a decision for each message entry.

```elixir
alias Jido.AI.Thread.Projection

{:ok, explanation} = Projection.explain(session, %{})

[
  %{seq: 0, state: :included, reason: :projected},
  %{seq: 1, state: :included, reason: :projected},
  %{seq: 3, state: :excluded, reason: :request_not_completed}
] = Enum.map(explanation.decisions, &Map.take(&1, [:seq, :state, :reason]))
```

The reasons are:

| Reason | Meaning |
| --- | --- |
| `:projected` | The message is in the projection. |
| `:request_not_completed` | Its run ended `:blocked` or `:failed`. |
| `:incomplete_tool_exchange` | A tool call has no result, or a tool result has no call. |
| `:outside_context_window` | An older turn did not fit the window. |

## Size the window

The `context` field on a request sets `max_messages` and `max_bytes`. Both count whole turns.

```elixir
alias Jido.AI.Thread.Projection

history =
  Enum.reduce(1..3, Jido.Session.new(id: "session:window", now: 2_000), fn number, current ->
    {:ok, current} = Projection.append(current, %{role: :user, content: "Question #{number}"})
    {:ok, current} = Projection.append(current, %{role: :assistant, content: "Answer #{number}"})
    current
  end)

{:ok, window} = Projection.project(history, %{max_messages: 4})

%{
  available_messages: 6,
  included_messages: 4,
  dropped_messages: 2,
  first_seq: 2,
  last_seq: 5
} = Map.drop(window, [:messages])

{:ok, oversized} = Projection.project(history, %{max_messages: 1})
2 = oversized.included_messages
```

The last call shows the guarantee for the newest turn. A limit of 1 still returns its 2 messages.

The ReAct defaults are 64 messages and 200,000 bytes. Set them on the Agent or per request:

<!-- partial -->
```elixir
ai do
  reasoning Jido.AI.Reasoning.ReAct do
    context do
      max_messages 16
      max_bytes 40_000
    end
  end
end
```

## Watch an incomplete tool exchange drop out

Each tool call needs a result with its `tool_call_id` before the assistant message can enter a request.

```elixir
alias Jido.AI.Thread.Projection

call = %{id: "call-1", name: "lookup_order", arguments: %{order_id: "5512"}}

open_session = Jido.Session.new(id: "session:tools", now: 3_000)
{:ok, open_session} = Projection.append(open_session, %{role: :user, content: "Check it."})

{:ok, open_session} =
  Projection.append(open_session, %{role: :assistant, content: "", tool_calls: [call]})

{:ok, open_messages} = Projection.messages(open_session)
[:user] = Enum.map(open_messages, & &1.role)

{:ok, closed_session} =
  Projection.append(open_session, %{
    role: :tool,
    name: "lookup_order",
    tool_call_id: "call-1",
    content: "",
    output: %{"status" => "packed"}
  })

{:ok, closed_messages} = Projection.messages(closed_session)
[:user, :assistant, :tool] = Enum.map(closed_messages, & &1.role)
```

## Get the ReqLLM context

`Jido.AI.Thread.Projection.context/2` returns the same data with a validated `ReqLLM.Context` under `:context`. `Jido.AI.Reasoning.Actions.ProjectConversation` uses it. Each message carries its source in `metadata.jido.source`, so you can trace a prompt message back to its entry. This function does not add instructions. The Action adds them when it opens the [model context](model-context-lifecycle.md).

```elixir
alias Jido.AI.Thread.Projection

{:ok, %{context: context}} = Projection.context(closed_session, %{})

messages = ReqLLM.Context.to_list(context)
[:user, :assistant, :tool] = Enum.map(messages, & &1.role)

%{type: :thread_entry, seq: 0} = hd(messages).metadata.jido.source
```

`Jido.AI.Thread.Projection.breakpoint/1` returns the `seq` of the last entry a projection can include, or `nil` when there is none.

```elixir
alias Jido.AI.Thread.Projection

2 = Projection.breakpoint(closed_session)
nil = Projection.breakpoint(Jido.Session.new(id: "session:empty"))
```

## Run a long conversation

Try the [long-running conversation Livebook](long-running-conversations.livemd) to keep a decision from Turn 1, choose a compaction interval and inspect cache counters before and after tool calls.

For a new long conversation, keep the full transcript in the application.
Give a durable Agent a caller-owned Session on each Turn. This limits the
amount of history that enters Flow validation and checkpoints.

Use an index of completed requests. Read their `session_entries` lazily,
newest request first. Keep entries within a request in their original order.
For a new conversation, pass an empty list. Return `{:error, reason}` in
the stream if a read fails. A missing row must not look like the end of
history.

```elixir
alias Jido.AI.Thread.Projection

limits = %{max_messages: 64, max_bytes: 200_000}
policy = Map.merge(limits, %{session_id: "conversation-42", max_session_bytes: 524_288})
{:ok, session} = Projection.window([], policy)
context = %{jido_ai_session: Jido.Session.encode(session)}
```

Pass `context` in the submission options. Set the request Signal's
`context` field to `limits`. ReAct applies those limits again after it adds
the new user message and after each tool round.

The selector keeps messages and the outcome of each included request.
It rejects incomplete tool exchanges and inconsistent run IDs. It reads
at most one extra eligible request to detect the boundary. The newest
complete request can exceed a model projection limit. If the JSON encoding
of the selected Session exceeds the separate byte budget, admission returns
`{:error, {:session_too_large, actual, limit}}`. Stop before submission and
review the policy. Bound the new input and tool output separately. The
Session limit does not cap total VM memory.

Use the original entry ID and references for audit. A rebuilt Session
assigns local sequence numbers. Keep failed and blocked replies in the
archive. Skip them in the index. Scope each archive to its tenant, Agent
address and conversation. Authorize recall separately.

### Adoption and rollback

Start with a fresh Agent address. A retained Agent-owned Session still
requires validation. Do not switch owners during an active request.
Reserve one Turn ID against the current archive revision. Submit with
`result_handoff: true`. Store the exact committed entries and their index
link together, then call `Jido.acknowledge_turn_result/3` and release the
reservation. After a timeout, reconcile the reserved ID with the archive.
A repeated ID does not suppress a second submission. Keep an unresolved
reservation until the outcome is known.

A tool review can transfer execution to a successor Turn. Keep the first
ID during the wait. Call
`Jido.turn_result(instance, address, {:chain, first_id})` to read a retained
terminal result. Acknowledge only the returned `result.turn_id`. A binary
lookup still requires the exact terminal ID. Upgrade the home node before
a remote caller uses the chain lookup.

To roll back, stop admissions and reconcile pending replies. Keep the
archive. Use the previous caller-owned Session builder on the next request
only if it can represent the required context within its budget. Otherwise
keep that conversation paused. New conversations can use the default
Agent-owned Session. No Jido checkpoint migration is required.

The [long-running ReAct example](https://github.com/agentjido/jido/blob/main/examples/20_context_and_memory_flows/20_05_long_running_agent/README.md)
shows deterministic trimming, optional model summaries, and reply recovery.
It includes an offline 1,000-Turn runner.

## Related

- [AI Requests and Sessions](requests-responses-and-sessions.livemd)
- [Model Context Lifecycle](model-context-lifecycle.md)
- [Sessions and Threads](../data/sessions-and-threads.md)
