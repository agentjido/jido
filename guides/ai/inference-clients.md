# Inference Clients

`Jido.AI.InferenceClient` is the boundary between Jido AI and whatever serves model calls. This guide shows how a client is selected and how to write your own, for tests, a gateway, or a provider ReqLLM does not reach.

For a complete example, [run a release review](release-review.md).
It uses a typed vote, an offline client and an optional local model.

## Ask for one object

For an Action that needs one answer, use `Jido.AI.generate_object/4`.
Declare a field-based `Jido.Joi` object. Jido sends a closed JSON Schema
to the configured client and checks the reply against the wire types and
the Joi constraints. A missing field and an invalid enum are errors. A
valid `"undecided"` is an answer.

```elixir
schema = Jido.Joi.object(%{verdict: Jido.Joi.enum(["yes", "no", "undecided"])})
vote = fn model, options ->
  Jido.AI.generate_object(model, "Approve this change?", schema, options)
end

offline = fn _, _, _, _ ->
  {:ok, %{object: %{"verdict" => "undecided"}, usage: %{output_tokens: 4}}}
end

{:ok, %{object: %{verdict: "undecided"}, usage: %{output_tokens: 4}}} =
  vote.("fixture:review", generate_object: offline)
```

To switch the same function to a local server, select a tag from
`ollama list` that supports structured output. This example uses
an installed model and a loopback endpoint.

<!-- partial -->
```elixir
vote.(%{provider: :ollama, id: "lfm3:latest"},
  base_url: "http://127.0.0.1:11434/v1",
  max_retries: 0,
  receive_timeout: 90_000
)
```

In an Action, pass `context: context` to honor client selection. Supply
`:generate_object` only as a trusted operation override. Jido rejects
a bound inference request because the object callback cannot receive its
binding. For a complete reasoning Turn, use a reasoning Flow.

## Give each participant a private view

Build a fresh request for each task. Select only the public statements
before building the message list. Do not put a private vote in that list.

```elixir
alias Jido.AI.Context

history = [ReqLLM.Context.user("The build passed")]
{:ok, prompt} = Context.compose("Cast a vote", history: history, history_limit: 6)
```

This works with Jido alone. For a profile and a private record, keep
the same call and add the two optional inputs. In this example the
trusted Action receives `context` from its root Flow. Enable the Character
Plugin on the Agent. Use either `:character` or `:profile` for one request.

```elixir
alias Jido.Memory.Actions.RecallForModel

recall = fn open ->
  Jido.Exec.run(RecallForModel, %{
    context: open,
    grant: :latest_position,
    max_evidence_bytes: 512
  }, context)
end

{:ok, prompt} =
  Context.compose("Cast a vote",
    character: Jido.Character.Plugin.profile(context),
    recall: recall,
    history: history,
    history_limit: 6
  )
```

Pass `prompt` to `Jido.AI.generate_object/4`. Only system text can
supply the profile. Each public message has one user or assistant text
part. Jido rebuilds those messages without metadata. The limit keeps
the last messages in the supplied order. The task comes last.

The [consumer test](https://github.com/agentjido/jido/blob/main/test/consumers/participant_context.exs)
binds a read to the voting Flow. It selects `:beliefs`, exposes only
`:position` and limits the result to one record. The evidence byte
limit can omit a large record. A denied read stops composition. Use a
trusted projection function. Keep the profile unchanged and append evidence
as user or assistant text. Composition removes message metadata. A projection
that replaces the profile or adds system messages or tools returns
`{:error, :invalid_recall}`. Passing a full Agent or recalling directly
from Agent state would bypass the model grant.

### Replace a Session without repeating history

Keep a separate audit Thread. In the [panel fixture](https://github.com/agentjido/jido/blob/main/test/consumers/participant_history.exs),
the application assigns visibility to each exchange. It adds only completed
public exchanges to the live panel Session. A failed attempt and its reason
remain available to an authorized auditor. A completed private ballot also
stays out of the panel Session. Completion alone cannot establish visibility.

For a new Session, pass those same authorized exchanges in newest-first
order to `Jido.AI.Thread.Projection.window/2`. For a reused Session, skip
that step. In both cases take the messages from
[`Projection.context/1`](thread-projection.md) once and pass them as
`:history` to `Context.compose/2`. Never append a second transcript.
Recheck record access on each call. The voting Action selects only visible
records before it takes the latest position. Do not store a previous
model request as public history.

This example uses a Jido Session and an offline object call. A provider
that retains its own history needs a separate reset when access changes.

## How a client is selected

`Jido.AI.InferenceClient.Selection.client!/1` picks a client for each operation in this order:

1. The `:jido_ai_inference_client` key in the Action context.
2. The `:ai_inference_client` key in the `:jido` application environment.
3. `Jido.AI.InferenceClient.ReqLLM`, which forwards each call to the matching `ReqLLM` function.

<!-- partial -->
```elixir
# config/test.exs
config :jido, ai_inference_client: MyApp.LocalModel
```

The context key applies to one call, so tests can use it with `async: true`:

<!-- partial -->
```elixir
MyApp.SupportAgent.cmd(agent, request, context: %{jido_ai_inference_client: MyApp.LocalModel})

Jido.AgentServer.call(server, request, timeout: 30_000, context: %{jido_ai_inference_client: MyApp.LocalModel})
```

## Record a synthetic call and replay it

Use a unique ID for each logical attempt. Include the round, participant,
operation and attempt number. Give all workers the session through
execution context. Join them before the callback returns.

```elixir
alias Jido.AI
alias Jido.Plugin.InferenceRecording, as: Recording
alias Jido.Joi

schema = Joi.object(%{vote: Joi.enum(["approve", "defer"])})
fixture = fn _, _, _, _ -> {:ok, %{object: %{"vote" => "defer"}}} end

call = fn run, question, options ->
  AI.generate_object("offline:vote", question, schema,
    Keyword.put(options, :context, Recording.bind(%{}, run, "1/ada/vote/1")))
end

{:ok, answer, tape} =
  Recording.record(fn run ->
    call.(run, "Approve this build?", generate_object: fixture)
  end)

saved = tape |> Jason.encode!() |> Jason.decode!()
{:ok, ^answer} = Recording.replay(saved, &call.(&1, "Approve this build?", []))
{:error, {:request_mismatch, [:messages]}} =
  Recording.replay(saved, &call.(&1, "Approve another build?", []))
```

The same context preparation and schema conversion run in both modes.
Replay does not require a configured provider client. Supply each option
once. Duplicate keys make the request ambiguous and fail before inference.
A different request fails before inference. The diagnostic names changed
fields. A repeated or missing ID fails the session even if an Action ignores
the error. Unused entries fail the final check. Replayed replies still
pass through output validation. Integer strings in token counts are stored
as numbers. Malformed or duplicate token counts return `:unsupported_recording`
because ignoring them can change the next budget decision. Common errors such as
`:timeout` keep their category. Unknown provider errors become `:provider_error`.

**Keep recordings private.** The recording includes response objects and
usage. Responses can repeat private input. Request and ID digests can also
reveal guesses about short inputs. Keep real recordings outside source
control, use restricted storage and delete them when the check is complete.
Create a public fixture with synthetic prompts, profiles and replies, and
inspect the serialized fixture before sharing it. No files are written by
Jido. Use `Recording.bind/3` to add a session to the execution context.
For a single structured call, `recording: {session, id}` is also available.
Use one binding per call.

### Combine both Plugins

Declare `plugins: [Jido.Plugin.InferenceBudget, Jido.Plugin.InferenceRecording]`
on an Agent to require both bindings. For a standalone Flow, pass the same
execution context to the Action. A host can also supply bindings to an
Agent without a declaration. The request limit runs first. The shared
budget reserves a permit before recording or replay. A blocked call leaves
the fixture entry unused.

<!-- partial -->
```elixir
alias Jido.Plugin.{InferenceBudget, InferenceRecording}

InferenceRecording.record(fn session ->
  InferenceBudget.with_run([model_calls: 2], fn context ->
    services = InferenceRecording.bind(context, session, "round-1/ada")
    Reviewer.cmd(agent, signal, context: services)
  end)
end)
```

Give each ReAct request a unique ID. The Plugin adds the attempt number
for each text call, including an output repair. It checks the saved account
ID and version as part of the options digest. It also checks whether the
request had an account binding. If a resumed request requires a binding
that the Turn did not save, it cannot use an unbound reply. An HTTP 429 or
503 failure keeps its retry behavior on replay. The fixture omits the
provider error text.

**Record older text fixtures again.** Their digests cannot identify which
account produced a reply. They fail with `{:request_mismatch, [:options]}`
even for an unbound request. Structured object calls keep the same request
digest. Text matching ignores telemetry, remaining time and generated
Thread entry identifiers.
The Plugin supports plain text replies with a stop or length finish reason.
It rejects streams and tool responses. Use a synthetic fixture for tests.
See the [Agent repair test](https://github.com/agentjido/jido/blob/main/examples/18_model_resilience/18_04_shared_budget/example_test.exs)
and the [standalone Flow](https://github.com/agentjido/jido/blob/main/examples/22_application_evaluation/22_04_behavioral_experiments/example.ex).

## Bind text inference to an account

A trusted host can pass `jido_ai_inference_binding: {"work", 2}` in the
Turn context with its client module. The Flow saves the opaque ID and
version for retries, model fallback and tool review. Use a stable client
configuration when a review can resume on another worker. Keep secrets
out of this reference and out of Signal data.

The selected client must implement `generate_text/4` or `stream_text/4`
for the requested mode. The last argument is the saved reference. Check
access to the requested model and resolve the current credential on each
attempt. A missing callback fails the attempt without a direct model call.
Unbound calls keep the three-argument interface.

## Write a client

A client must export all 22 required callbacks. Selection checks this each time, even when the Flow uses only one of them. For unbound requests, `Jido.AI.Reasoning.ReAct` and the other built-in reasoning Flows call `generate_text/3`, or `stream_text/3` when the request sets `stream: true`. `Jido.AI.Actions.Embed` calls `embed/3`.

This client returns a fixed reply and returns `{:error, :not_supported}` for what it does not serve:

```elixir
defmodule InferenceGuide.CannedReplies do
  @behaviour Jido.AI.InferenceClient

  @impl true
  def generate_text(model, context, options) do
    {:ok,
     %ReqLLM.Response{
       id: "canned-1",
       model: model,
       context: context,
       message: ReqLLM.Context.assistant("Temperature was #{inspect(options[:temperature])}."),
       finish_reason: :stop,
       usage: %{input_tokens: 8, output_tokens: 4}
     }}
  end

  @impl true
  def embed(_model, input, _options) do
    vectors = input |> List.wrap() |> Enum.map(&[String.length(&1) * 1.0])
    {:ok, %{embedding: vectors, usage: %{input_tokens: length(vectors)}}}
  end

  @impl true
  def evaluation_models, do: []

  @handled [generate_text: 3, embed: 3, evaluation_models: 0]

  for {name, arity} <- Jido.AI.InferenceClient.behaviour_info(:callbacks), {name, arity} not in @handled do
    @impl true
    def unquote(name)(unquote_splicing(Macro.generate_arguments(arity, __MODULE__))),
      do: {:error, :not_supported}
  end
end

defmodule InferenceGuide.Agent do
  use Jido.AI.Agent, name: "inference_guide_agent"

  ai do
    reasoning Jido.AI.Reasoning.ReAct do
      options %{temperature: 0.1}
    end
  end
end

agent = InferenceGuide.Agent.instantiate!(id: "inference-1")

{:ok, _agent, [%{signal: reply}]} =
  InferenceGuide.Agent.cmd(
    agent,
    InferenceGuide.Agent.request_signal!(%{input: "Hello"}),
    context: %{jido_ai_inference_client: InferenceGuide.CannedReplies}
  )

%{status: :completed, output: "Temperature was 0.1."} = reply.data
```

The `generate_text/3` arguments are the model string, a `ReqLLM.Context`, and a keyword list of options. Read [Configure ReqLLM](req-llm-configuration.livemd) for what the options contain.

## What a response must contain

For `generate_text/3`, return `{:ok, %ReqLLM.Response{}}` with these fields:

| Field | Purpose |
| --- | --- |
| `:id`, `:model`, `:context` | Identify the call. They are recorded on the model attempt. |
| `:message` | An assistant message from `ReqLLM.Context.assistant/2`. Pass `tool_calls:` to request tools. |
| `:finish_reason` | `:stop` or `:tool_calls` proceed. Other values fail the output guard. `:length` means the response hit a token limit, such as `options.max_tokens`. |
| `:usage` | Input and output token counts, plus any cost facts. Use `nil` when the source has none. |
| `:object` | The decoded structured output, as a map with string keys, when the request has an `output_schema`. |

A `{:error, reason}` return does not raise. It becomes a model attempt with `status: :error`, and [ReAct](react-reasoning.livemd) decides whether to retry. These reasons are retryable: ReqLLM timeout errors, ReqLLM request errors with status 408, 409, 425, 429, 500, 502, 503, or 504, the transport atoms such as `:timeout` and `:closed`, and any reason whose inspected text contains `timeout`, `overload`, `rate_limit`, `rate limit`, `unavailable`, or `closed`.

## Serve embeddings

`Jido.AI.Actions.Embed` is an ordinary Action. It defaults to the model `"openai:text-embedding-3-small"`, passes `return_usage: true`, and expects `embedding` and `usage` keys from `embed/3`.

```elixir
{:ok, %{embedding: [[6.0], [5.0]], usage: %{input_tokens: 2}}} =
  Jido.Exec.run(
    Jido.AI.Actions.Embed,
    %{input: ["refund", "order"]},
    %{jido_ai_inference_client: InferenceGuide.CannedReplies}
  )
```

Run it as a route target or a Flow step, the same as any other Action.

## Invalid clients

A client that is not loaded, or that lacks a callback, raises `ArgumentError` in `Jido.AI.InferenceClient.Selection.client!/1` with `"invalid Jido AI inference client: ..."`. Inside an Agent turn, the model call records this as a model error that cannot be retried. `cmd/3` returns a reply with `status: :failed`, the same shape as any other model error, and the reason holds the message.

```elixir
true = Jido.AI.InferenceClient.Selection.client!(%{jido_ai_inference_client: InferenceGuide.CannedReplies}) == InferenceGuide.CannedReplies

"invalid Jido AI inference client: InferenceGuide.Missing" =
  try do
    Jido.AI.InferenceClient.Selection.client!(%{jido_ai_inference_client: InferenceGuide.Missing})
  rescue
    error in ArgumentError -> error.message
  end

{:ok, _agent, [%{signal: failed}]} =
  InferenceGuide.Agent.cmd(
    agent,
    InferenceGuide.Agent.request_signal!(%{input: "Hello"}),
    context: %{jido_ai_inference_client: InferenceGuide.Missing}
  )

%{status: :failed, reason: "invalid Jido AI inference client: InferenceGuide.Missing"} = failed.data
```

## Related

- [Configure ReqLLM](req-llm-configuration.livemd) configures the default client.
- [Model Capabilities](model-capabilities.md) lists what each callback serves.
- [Test AI Agents](testing-ai-agents.livemd) uses a local client in ExUnit.
