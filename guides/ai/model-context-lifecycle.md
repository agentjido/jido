# Model Context Lifecycle

`Jido.AI.Context` wraps the exact data of one ReqLLM call as it moves from open to prepared to completed. This guide explains each stage and how to read the record it leaves. The context here is the model call's messages and tools. It is separate from the Action context map.

## The three stages

A built-in reasoning Flow creates one `Jido.AI.Context` for each model call:

| Stage | Set by | What it allows |
| --- | --- | --- |
| `:open` | `Jido.AI.Context.new/2` | `Jido.AI.Context.transform/3` can change the messages and tools. |
| `:prepared` | `Jido.AI.Context.prepare/2` | The model, context, and options are frozen, and a digest of them is stored. |
| `:completed` | `Jido.AI.Context.complete/3` | The ReqLLM result is attached. Nothing can change after this. |

In a ReAct model round, `Jido.AI.Reasoning.Actions.ProjectConversation` opens the context from the Thread. It puts the instructions first and any repair instruction last. `Jido.AI.Reasoning.Actions.CallModel` then adds the tools, prepares, calls the inference client with the prepared request, and completes the context. The context is rebuilt for every model call and is not stored.

## Change one ReAct attempt

Use the request's `context` limits to select whole Turns. The limits apply
to every call. A guard can refuse an input, tool or answer. If you need
different messages on a specific call, define `jido_react_context/2` on
your Agent. The following function adds one hint to the second call only.

```elixir
def jido_react_context(context, %{model_call: 2}) do
  hint = ReqLLM.Context.system("Use the exact ticket reference.")
  %{context | messages: [hint | context.messages]}
end

def jido_react_context(context, _attempt), do: context
```

The standard [ReAct loop](react-reasoning.livemd) calls this function
after projection and before it sets the tools. The function receives a
`ReqLLM.Context` and the call identifiers described in
`Jido.AI.Reasoning.ReAct`. Return the context, `{:ok, context}` or
`{:error, reason}`. An invalid return prevents inference.

Keep tool requests with their results. Do not repeat the user input.
Use a deterministic function without side effects. The named transform
runs once on each open context. Its changes stay out of the source
Thread. A retry or recovery can create a new context. A shared inference
budget can stop a prepared request before the provider call. Count
provider calls at the inference boundary.

The loop still owns budgets, approval, output checks and repeated-call
detection. Omit the function to keep the standard projection.

## Walk through a call

The module has no process and does not know about Threads, tools, or reasoning. You can drive it with a plain `ReqLLM.Context`.

```elixir
alias Jido.AI.Context

messages =
  ReqLLM.Context.new([
    ReqLLM.Context.system("Answer shipping questions."),
    ReqLLM.Context.user("Where is order 5512?")
  ])

{:ok, open} = Context.new(messages, metadata: %{order_id: "5512"})

:open = open.stage
```

`Jido.AI.Context.transform/3` changes the open context. Its operation ID makes the change idempotent, so a repeat with the same ID returns the context without running the function.

```elixir
alias Jido.AI.Context

add_note = fn req_llm_context ->
  note = ReqLLM.Context.system("The carrier reports a one-day delay.")
  %{req_llm_context | messages: req_llm_context.messages ++ [note]}
end

{:ok, transformed} = Context.transform(open, "carrier-note:1", add_note)
{:ok, ^transformed} = Context.transform(transformed, "carrier-note:1", add_note)

3 = length(transformed.request.context.messages)
```

`Jido.AI.Context.prepare/2` requires a model and freezes the request. A later transform returns an error.

```elixir
alias Jido.AI.Context

{:ok, prepared} =
  Context.prepare(transformed, model: "openai:gpt-4o-mini", options: [temperature: 0.0])

:prepared = prepared.stage
{:error, :context_not_open} = Context.transform(prepared, "late", & &1)

true = is_binary(prepared.digest)
```

`Jido.AI.Context.complete/3` attaches `{:ok, %ReqLLM.Response{}}` or `{:error, reason}`. The request does not change.

```elixir
alias Jido.AI.Context

assistant = ReqLLM.Context.assistant("Order 5512 arrives one day late.")

response = %ReqLLM.Response{
  id: "local",
  model: "openai:gpt-4o-mini",
  context: ReqLLM.Context.append(prepared.request.context, assistant),
  message: assistant,
  finish_reason: :stop,
  usage: %{input_tokens: 12, output_tokens: 7}
}

{:ok, completed} = Context.complete(prepared, {:ok, response})

:completed = completed.stage
{:error, :context_already_completed} = Context.complete(completed, {:error, :timeout})
```

Calling `complete/3` on an open context returns `{:error, :context_not_prepared}`.

## Inspect with snapshots

`Jido.AI.Context.Snapshot` turns a stage into a portable record. Its `:content` option sets how much message content the record holds:

| `:content` | Messages | Use |
| --- | --- | --- |
| `:none` | Digests and shape only | Long-lived records. |
| `:redacted` (default) | `"[REDACTED]"` placeholders | Logs. |
| `:full` | The full text | Local debugging. |

`new/2` on `Jido.AI.Context.Snapshot` is marked `@doc false`, but no other public function builds a snapshot, so the example below uses it. `Jido.AI.Context.Snapshot.diff/2`, `Jido.AI.Context.Snapshot.encode/1`, and `Jido.AI.Context.Snapshot.decode/1` work on what it returns.

```elixir
alias Jido.AI.Context.Snapshot

before_change = Snapshot.new(open, content: :full)
after_change = Snapshot.new(prepared, content: :full)

%{
  request_changed: true,
  messages_changed: true,
  message_count: %{before: 2, after: 3},
  before: %{stage: :open},
  after: %{stage: :prepared}
} = Snapshot.diff(before_change, after_change)

summary = Snapshot.new(completed, content: :none)

%{message_count: 3, tool_count: 0, roles: %{system: 2, user: 1}} = summary.shape

{:ok, %{"type" => "jido.ai.context.snapshot", "stage" => "completed"}} =
  summary |> Snapshot.encode() |> Snapshot.decode()
```

Snapshots replace the values of sensitive option names, such as `api_key`, `password`, or any name that ends in `_secret`, with `"[REDACTED]"`. This applies at every content level. At `:none` and `:redacted`, snapshots also replace tool output in message metadata with a digest.

## Read what a request recorded

`Jido.AI.Reasoning.Actions.RecordModelAttempt` stores two `:none` snapshots as JSON on each model attempt: `context.before` from the prepared stage and `context.after` from the completed stage. Find them on `model_attempts` in the reply or on `:ai_model_attempt` entries in the Thread. Use the request digest to compare attempts. The recorded snapshots keep message and tool counts and summaries of the available tools. Use the Thread to inspect individual messages and tool results. An older attempt can contain per-message details.

Run any AI request and decode them:

```elixir
alias Jido.AI.Context.Snapshot

defmodule ContextGuide.LocalModel do
  @behaviour Jido.AI.InferenceClient

  @impl true
  def generate_text(model, context, _options) do
    {:ok,
     %ReqLLM.Response{
       id: "local",
       model: model,
       context: context,
       message: ReqLLM.Context.assistant("It ships Friday."),
       finish_reason: :stop,
       usage: %{input_tokens: 4, output_tokens: 3}
     }}
  end

  @impl true
  def evaluation_models, do: []

  for {name, arity} <- Jido.AI.InferenceClient.behaviour_info(:callbacks),
      {name, arity} not in [generate_text: 3, evaluation_models: 0] do
    @impl true
    def unquote(name)(unquote_splicing(Macro.generate_arguments(arity, __MODULE__))),
      do: {:error, :not_supported}
  end
end

defmodule ContextGuide.ShippingAgent do
  use Jido.AI.Agent, name: "shipping_agent"

  ai do
    reasoning Jido.AI.Reasoning.ReAct
  end
end

agent = ContextGuide.ShippingAgent.instantiate!(id: "shipping-1")

{:ok, _agent, [%{signal: reply}]} =
  ContextGuide.ShippingAgent.cmd(
    agent,
    ContextGuide.ShippingAgent.request_signal!(%{input: "When does it ship?"}),
    context: %{jido_ai_inference_client: ContextGuide.LocalModel}
  )

%{context: %{format: "jido.ai.context.snapshot+json", before: before_json, after: after_json}} =
  hd(reply.data.model_attempts)

prepared_record = Snapshot.decode!(before_json)
completed_record = Snapshot.decode!(after_json)

{"prepared", "completed"} = {prepared_record["stage"], completed_record["stage"]}
%{"roles" => %{"system" => 1, "user" => 1}} = prepared_record["shape"]
true = prepared_record["digest"] == completed_record["digest"]
```

The digest stays the same across the two stages because `complete/3` does not change the request.

## Inspect one attempt

The default attempt snapshots contain a summary. To get a separate report,
attach a local `:telemetry` handler before the request. Detach it when
you finish. For example, a test can forward one Turn's reports to its owner.

```elixir
defmodule ContextGuide.Observer do
  def receive_attempt(_event, _measurements, %{turn_id: id, explanation: report}, {id, owner})
      when is_binary(id) do
    send(owner, {:model_attempt, report})
  end

  def receive_attempt(_, _, _, _), do: :ok

  # Supply the authorized Turn ID and run the request inside the callback.
  def observe(turn_id, run) do
    handler = make_ref()

    :ok =
      :telemetry.attach(handler, Jido.AI.Context.Explanation.event(),
        &__MODULE__.receive_attempt/4, {turn_id, self()})

    try do
      run.()
    after
      :telemetry.detach(handler)
    end
  end
end
```

The event is `[:jido, :ai, :model, :context_explanation]`. Its metadata
carries the available `agent_id`, `turn_id`, `trace_id` and `span_id`.
Check the emitting runtime and partition before you display data. A local
handler can receive events for other Agents. Keep identifiers opaque, use
bounded storage and apply the same access rules as for the Turn.

The `explanation` map has `version: 1`. Use `request_id`, `run_id`,
`model_attempt_id` and the source `thread_rev` to compare attempts.
A retry gets a new ID. The one-based `model_call` and `model_attempt`
describe the proposed call and the attempt on the selected model. Count
`client_invoked: true` to measure real client calls.

| Stage | What Jido observed |
| --- | --- |
| `:projected` | Jido selected history but did not prepare a request. A local limit or a failed transform can stop here. |
| `:prepared` | A request exists. A shared budget or a client configuration error prevented invocation. |
| `:replayed` | A recording supplied the response or recorded failure. |
| `:invoked` | Jido called the inference client. This includes streaming and failed calls. It does not prove that a remote service received the request. |

`budget` names a limit when one stopped the call. `request_digest` is the
prepared request digest. Both the digest and `prepared` are absent
(`nil`) at the projected stage. Each available summary gives the message
count and `bytes_by_role`. Sizes use the Erlang external size of each
message without its metadata. Use them for local comparisons. Message lengths can reveal information about the source. Restrict the reports to people authorized to inspect that Turn. Provider
wire size and token usage can differ.

`entries` retains the Thread sequence, projection state and reason. A
failed or blocked request has reason `:request_not_completed`. Other
reasons include `:incomplete_tool_exchange` and `:outside_context_window`.
Compare `before_bytes`, `after_bytes` and `change` to see whether the
transform shortened, changed or removed an included message. A shortened
message has fewer encoded bytes. The Agent decides which content to
shorten. The source Thread is unchanged.

`operations` reports the standard names `react-context` and
`model-request` and whether each changed the context digest. The report
matches messages by source entry ID and sequence. If a custom transform
drops that identity or duplicates it, a change can be `:unavailable`.
Check `details` for `:complete`, `:partial` or `:unavailable`. Never
infer an empty context from a missing report.

Each report fits within `Jido.AI.Context.Explanation.max_bytes/0` (16 KiB)
as JSON and as an Erlang external term. It keeps up to 48 entries. Recent
changes have priority, then recent decisions. Compare `entry_count` with
the retained entries and check `truncated`. The report contains no prompts,
tool arguments, results, raw references or provider errors. A host that
does not subscribe gets the usual snapshots only.

## Related

- [Thread Projection](thread-projection.md) decides which messages open a context.
- [Inference Clients](inference-clients.md) receive the prepared request.
- [Tool Calls and Results](tool-calls-and-results.md) add tool messages to the next context.
