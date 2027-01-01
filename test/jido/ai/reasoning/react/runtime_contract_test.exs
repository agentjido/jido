defmodule Jido.AI.Reasoning.ReAct.RuntimeContractTest do
  use Covenant.Case, component: "jido.ai.react", async: false

  @moduletag obligation: [
               "jido.ai.react.I1",
               "jido.ai.react.I2",
               "jido.ai.react.I3",
               "jido.ai.react.I4",
               "jido.ai.react.I5",
               "jido.ai.react.I6",
               "jido.ai.react.I7",
               "jido.ai.react.I8"
             ]

  import Mimic
  import Jido.Test.AI.ReActRuntime

  alias Jido.AgentServer, as: Server
  alias Jido.AI.Reasoning.Actions.{FinalizeTurn, StartRequest}
  alias Jido.AI.Reasoning.ReAct
  alias Jido.AI.Thread.Projection
  alias Jido.Test.AI.FlowToolAgent
  alias Jido.Test.AI.LargeOutputAgent
  alias Jido.Test.AI.SimpleAgent
  alias Jido.Test.AI.Tools

  defmodule DateTimeTool do
    use Jido.Action,
      name: "react_datetime_tool",
      description: "Return one UTC instant"

    @impl true
    def run(_params, _context), do: {:ok, %{at: ~U[2026-11-03 12:00:00Z]}}
  end

  defmodule DateTimeAgent do
    use Jido.AI.Agent,
      name: "react_datetime_agent",
      description: "Use a tool that returns a DateTime"

    ai do
      reasoning Jido.AI.Reasoning.ReAct

      tools do
        action DateTimeTool
      end
    end
  end

  defmodule Ticket do
    use Jido.Action,
      name: "ticket",
      description: "Act on one ticket reference",
      schema: Jido.Joi.object(%{ref: Jido.Joi.string()})

    @impl true
    def run(%{ref: ref}, _context) do
      send(__MODULE__, {:ran, ref})

      case ref do
        "lookup" ->
          {:ok, %{ref: "abcD"}}

        "secret" ->
          {:ok, %{receipt: "private-receipt"}}

        "failed" ->
          {:error, Jido.Error.execution_error("private-failure")}

        "send" ->
          signal = Jido.Signal.new!("ticket.sent", %{}, source: "/test")
          effect = Jido.Agent.Directive.emit(signal, {:named, target: {:name, __MODULE__}})
          {:ok, %{receipt: "private-receipt"}, [effect]}

        _ ->
          {:ok, %{used: ref}}
      end
    end
  end

  defmodule TicketGuard do
    use Jido.Action,
      name: "ticket_guard",
      schema: Jido.Joi.map(),
      output_schema: Jido.Joi.object(%{allowed: Jido.Joi.boolean(), reason: Jido.Joi.optional(Jido.Joi.string())})

    @impl true
    def on_before_validate_params(%{call: %{params: %{ref: "invalid-input"}}}), do: {:error, :bad_input}
    def on_before_validate_params(params), do: {:ok, params}

    @impl true
    def run(%{outcome: outcome, call: call}, _context) do
      send(Ticket, {:checked_result, call.id})

      case outcome do
        %{value: %{used: "fail-result"}} -> {:error, :guard_unavailable}
        %{value: %{receipt: _}} -> {:ok, %{allowed: false, reason: "Already sent. Do not repeat."}}
        %{status: :error} -> {:ok, %{allowed: false, reason: "Cannot display failure."}}
        _ -> {:ok, %{allowed: true}}
      end
    end

    def run(%{call: %{params: %{ref: ref}}}, _context) do
      send(Ticket, {:checked_call, ref})

      case ref do
        "abcd" ->
          {:ok, %{allowed: false, reason: "Copy the exact reference.", retryable?: true, internal: "private-data"}}

        "fail" ->
          {:error, :guard_unavailable}

        "invalid-output" ->
          {:ok, %{allowed: true, reason: 42}}

        "bad" ->
          {:ok, %{allowed: false, reason: "Retry", retryable?: :unknown}}

        "crash" ->
          raise "private-crash"

        "effect" ->
          {:ok, %{allowed: true}, [:forbidden]}

        _ ->
          {:ok, %{allowed: true}}
      end
    end
  end

  defmodule TicketAgent do
    use Jido.AI.Agent, name: "ticket_agent"

    ai do
      reasoning Jido.AI.Reasoning.ReAct

      tools do
        action Ticket
      end
    end

    def jido_react_guards, do: %{tool_call: TicketGuard, tool_result: TicketGuard}
  end

  defmodule CheckAnswer do
    use Jido.Action, name: "check_ticket_answer", schema: Jido.Joi.map()

    @impl true
    def run(%{outcome: outcome}, _) do
      send(Ticket, {:checked_answer, outcome.text})
      {:ok, %{allowed: outcome.text == "Done", reason: "Check the answer."}}
    end
  end

  defmodule ContextAgent do
    use Jido.AI.Agent, name: "ticket_context_agent"

    ai do
      reasoning Jido.AI.Reasoning.ReAct

      tools do
        action Ticket
      end
    end

    def jido_react_guards, do: %{tool_call: TicketGuard, output: CheckAnswer}

    def jido_react_context(context, %{model_call: call}) do
      send(Ticket, {:prepared, call})

      case {call, List.last(context.messages)} do
        {2, _} ->
          hint = ReqLLM.Context.system("Use exact case.")
          %{context | messages: [hint | context.messages]}

        {1, %{role: :user, content: [%{text: "Invalid"}]}} ->
          :invalid

        _ ->
          context
      end
    end
  end

  setup :set_mimic_global
  setup :verify_on_exit!

  @tag obligation: ["jido.ai.react.I9", "jido.ai.react.I12"]
  test "the fixed loop and public ModelRound produce the same guarded model result" do
    expect(ReqLLM, :generate_text, 2, fn model, context, _options ->
      assert model == "openai:gpt-4o-mini"

      assert Enum.map(ReqLLM.Context.to_list(context), &{&1.role, message_text(&1)}) ==
               [system: "Answer briefly.", user: "Say ready."]

      {:ok, response(model, context, "Ready.", "equivalent-model-round")}
    end)

    assert {:ok, turn} =
             StartRequest.run(
               %{
                 input: "Say ready.",
                 instructions: "Answer briefly.",
                 model: "openai:gpt-4o-mini",
                 options: %{api_key: "offline"},
                 max_model_calls: 1,
                 context_window: %{}
               },
               %{}
             )

    refute Map.has_key?(turn, :react_context)

    assert {:ok, %{done: true, decision: %{kind: :complete, output: outcome}}} =
             Jido.Exec.run(ReAct.Actions.Advance, %{state: %{done: false, turn: turn}})

    assert {:ok, %{response: fixed}} = FinalizeTurn.run(%{outcome: outcome}, %{})

    routes = %{model: ReAct.ModelRound, review: ReAct.ToolReview, tools: ReAct.ModelRound}

    assert {:ok, %{response: authored}} =
             Jido.Exec.run(ReAct.ModelRound, %{turn: turn, routes: routes})

    assert Map.take(fixed, [:status, :model_calls, :output]) ==
             %{status: :completed, model_calls: 1, output: "Ready."}

    assert Map.take(authored, [:status, :model_calls, :output]) ==
             Map.take(fixed, [:status, :model_calls, :output])

    assert [fixed_attempt] = fixed.model_attempts
    assert [authored_attempt] = authored.model_attempts
    timing = [:started_at_ms, :completed_at_ms]
    assert Map.drop(fixed_attempt.outcome, timing) == Map.drop(authored_attempt.outcome, timing)
  end

  test "a Flow executes through the model tool contract" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    expect(ReqLLM, :generate_text, 2, fn model, context, options ->
      case Agent.get_and_update(calls, fn count -> {count + 1, count + 1} end) do
        1 ->
          assert Enum.map(options[:tools], & &1.name) == ["add_flow"]
          call = ReqLLM.ToolCall.new("flow-1", "add_flow", ~s({"left":2,"right":3}))
          {:ok, tool_response(model, context, [call], "flow-tool")}

        2 ->
          tool_result = context |> ReqLLM.Context.to_list() |> List.last()
          assert tool_result.metadata.tool_output == %{"value" => 5}
          {:ok, response(model, context, "The result is 5.", "flow-final")}
      end
    end)

    agent = FlowToolAgent.instantiate!(id: "flow-tool-agent")

    assert {:ok, %{status: :completed, tool_attempts: [attempt]}, _agent} =
             run_as(FlowToolAgent, agent, %{input: "Add 2 and 3"})

    assert attempt.tool == %{
             kind: :flow,
             name: "add_flow",
             flow: Atom.to_string(Tools.AddFlow),
             id: "jido.ai/examples/tools/add-flow",
             vsn: 1
           }
  end

  test "a second request projects the complete committed conversation" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    expect(ReqLLM, :generate_text, 2, fn model, context, _options ->
      call = Agent.get_and_update(calls, fn count -> {count + 1, count + 1} end)
      messages = ReqLLM.Context.to_list(context)

      case call do
        1 ->
          assert Enum.map(messages, & &1.role) == [:system, :user]
          {:ok, response(model, context, "First answer", "first")}

        2 ->
          assert Enum.map(messages, & &1.role) == [:system, :user, :assistant, :user]

          assert Enum.map(Enum.drop(messages, 1), &message_text/1) == [
                   "First question",
                   "First answer",
                   "Second question"
                 ]

          {:ok, response(model, context, "Second answer", "second")}
      end
    end)

    agent = SimpleAgent.instantiate!(id: "conversation-agent")
    {:ok, _first, agent} = run(agent, %{input: "First question"})
    {:ok, second, agent} = run(agent, %{input: "Second question"})

    assert second.output == "Second answer"
    assert agent.state.session.rev == 8

    messages =
      agent.state.session.thread.entries
      |> Enum.filter(&(&1.kind == :ai_message))
      |> Enum.map(& &1.payload["role"])

    assert messages == ["user", "assistant", "user", "assistant"]
  end

  test "a validated structured output tool response completes as a final answer" do
    object = %{"summary" => "It works."}

    expect(ReqLLM, :generate_text, fn model, context, _options ->
      call =
        ReqLLM.ToolCall.new(
          "structured-output-1",
          "structured_output",
          JSON.encode!(object)
        )

      response = tool_response(model, context, [call], "structured-output-response")
      {:ok, %{response | object: object}}
    end)

    agent = SimpleAgent.instantiate!(id: "structured-output-agent")

    assert {:ok, result, agent} =
             run(agent, %{
               input: "Summarize.",
               output_schema: %{
                 "type" => "object",
                 "properties" => %{"summary" => %{"type" => "string"}},
                 "required" => ["summary"],
                 "additionalProperties" => false
               },
               tool_policy: %{requirement: :disabled},
               limits: %{model_calls: 1}
             })

    assert result.status == :completed
    assert result.output == object
    assert result.model_calls == 1
    assert result.tool_calls == 0

    assert [attempt] = result.model_attempts
    assert attempt.outcome.kind == :final_answer
    assert attempt.outcome.output == object
    assert attempt.outcome.tool_calls == []

    assistant =
      agent.state.session.thread.entries
      |> Enum.filter(&(&1.kind == :ai_message and &1.payload["role"] == "assistant"))
      |> List.last()

    assert assistant.payload["content"] == JSON.encode!(object)
    assert assistant.payload["tool_calls"] == []
  end

  test "provider prompt-cache usage remains in the model attempt and aggregate usage" do
    usage = %{
      input_tokens: 100,
      output_tokens: 10,
      cache_read_tokens: 0,
      cache_write_tokens: 80,
      cache_write_tokens_by_ttl: %{"5m" => 80},
      input_includes_cached: true
    }

    expect(ReqLLM, :generate_text, fn model, context, options ->
      assert model == "anthropic:claude-haiku-4-5"

      assert options[:provider_options] == %{
               anthropic_prompt_cache: true,
               anthropic_prompt_cache_ttl: "5m"
             }

      {:ok, response(model, context, "Cached answer", "cache", usage)}
    end)

    agent = SimpleAgent.instantiate!(id: "cache-agent")

    assert {:ok, result, agent} =
             run(agent, %{
               input: "Cache this",
               model: "anthropic:claude-haiku-4-5",
               prompt_cache: %{enabled: true, ttl: "5m"}
             })

    assert result.usage.cache_write_tokens == 80
    assert result.usage.cache_write_tokens_by_ttl == %{"5m" => 80}

    [attempt] = result.model_attempts
    assert attempt.prompt_cache.requested
    assert attempt.prompt_cache.requested_ttl == "5m"
    assert attempt.prompt_cache.write_tokens == 80

    [write] = attempt.prompt_cache.writes
    assert attempt.prompt_cache.observed_at_ms == write.observed_at_ms
    assert is_integer(write.observed_at_ms) and write.observed_at_ms > 0
    assert write.ttl == "5m"
    assert write.ttl_ms == 300_000
    assert write.token_count == 80
    assert write.estimated_expires_at_ms == write.observed_at_ms + write.ttl_ms
    assert attempt.context.format == "jido.ai.context.snapshot+json"
    before_context = Jido.AI.Context.Snapshot.decode!(attempt.context.before)
    after_context = Jido.AI.Context.Snapshot.decode!(attempt.context.after)
    refute Enum.any?(Map.keys(before_context["operations"]), &String.starts_with?(&1, "react-context:"))
    assert before_context["stage"] == "prepared"
    assert before_context["response"] == nil
    assert after_context["stage"] == "completed"
    assert after_context["response"]["call_metadata"]["usage"]["input_tokens"] == 100

    assert get_in(after_context, ["request", "options", "provider_options", "anthropic_prompt_cache"])

    assert after_context["shape"]["message_count"] == 2

    outcome = List.last(agent.state.session.thread.entries)
    assert outcome.kind == :ai_request_outcome
    assert get_in(outcome.payload, ["usage", "cache_write_tokens_by_ttl", "5m"]) == 80
  end

  test "a retryable provider failure can fall back without becoming a conversation message" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    expect(ReqLLM, :generate_text, 2, fn model, context, _options ->
      call = Agent.get_and_update(calls, fn count -> {count + 1, count + 1} end)

      case call do
        1 ->
          assert model == "openai:gpt-4o-mini"

          {:error,
           ReqLLM.Error.API.Request.exception(
             reason: "too many requests",
             status: 429,
             request_body: %{api_key: "must-not-be-recorded"}
           )}

        2 ->
          assert model == "anthropic:claude-haiku-4-5"
          assert Enum.map(ReqLLM.Context.to_list(context), & &1.role) == [:system, :user]
          {:ok, response(model, context, "Fallback answer", "fallback")}
      end
    end)

    agent = SimpleAgent.instantiate!(id: "fallback-agent")

    assert {:ok, result, agent} =
             run(agent, %{
               input: "Use a fallback",
               fallback_models: ["anthropic:claude-haiku-4-5"],
               limits: %{retries: 0}
             })

    assert result.status == :completed
    assert result.output == "Fallback answer"
    assert result.model_calls == 2
    assert result.retries == 1

    roles =
      agent.state.session.thread.entries
      |> Enum.filter(&(&1.kind == :ai_message))
      |> Enum.map(& &1.payload["role"])

    assert roles == ["user", "assistant"]
    attempts = Jido.Thread.filter_by_kind(agent.state.session.thread, :ai_model_attempt)
    assert [_, _] = attempts
    refute attempts |> hd() |> Map.fetch!(:payload) |> Jason.encode!() =~ "must-not-be-recorded"
  end

  test "a successful tool round starts a new retry budget for the next model round" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    expect(ReqLLM, :generate_text, 3, fn model, context, _options ->
      call = Agent.get_and_update(calls, fn count -> {count + 1, count + 1} end)

      case call do
        1 ->
          tool_calls = [ReqLLM.ToolCall.new("add-retry", "add", ~s({"left":8,"right":5}))]
          {:ok, tool_response(model, context, tool_calls, "tool-request")}

        2 ->
          {:error, :timeout}

        3 ->
          assert Enum.map(ReqLLM.Context.to_list(context), & &1.role) == [
                   :system,
                   :user,
                   :assistant,
                   :tool
                 ]

          {:ok, response(model, context, "The result is 13.", "retry-complete")}
      end
    end)

    agent = SimpleAgent.instantiate!(id: "tool-retry-agent")

    assert {:ok, result, agent} =
             run(agent, %{input: "Add 8 and 5", limits: %{retries: 1}})

    assert result.status == :completed
    assert result.output == "The result is 13."
    assert result.model_calls == 3
    assert result.tool_rounds == 1
    assert result.retries == 1
    assert result.tool_calls == 1
    assert [_, _, _] = Jido.Thread.filter_by_kind(agent.state.session.thread, :ai_model_attempt)
  end

  test "two sequential tool rounds keep a valid model conversation" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    expect(ReqLLM, :generate_text, 3, fn model, context, _options ->
      case Agent.get_and_update(calls, fn count -> {count + 1, count + 1} end) do
        1 ->
          tool_calls = [ReqLLM.ToolCall.new("add-round", "add", ~s({"left":2,"right":3}))]
          usage = Map.merge(usage(10, 2, 3, 0), %{tool_use_input_tokens: 2, reasoning_cost: 0.03})
          {:ok, tool_response(model, context, tool_calls, "round-one", usage)}

        2 ->
          assert roles(context) == [:system, :user, :assistant, :tool]

          tool_calls = [
            ReqLLM.ToolCall.new("multiply-round", "multiply", ~s({"left":5,"right":4}))
          ]

          {:ok, tool_response(model, context, tool_calls, "round-two", usage(20, 2, 0, 5))}

        3 ->
          assert roles(context) == [
                   :system,
                   :user,
                   :assistant,
                   :tool,
                   :assistant,
                   :tool
                 ]

          usage = Map.merge(usage(30, 4, 2, 0), %{tool_use_input_tokens: 3, reasoning_cost: 0.02})
          {:ok, response(model, context, "The result is 20.", "round-final", usage)}
      end
    end)

    agent = SimpleAgent.instantiate!(id: "multi-round-agent")
    assert {:ok, result, agent} = run(agent, %{input: "Add 2 and 3, then multiply by 4"})

    assert result.status == :completed
    assert result.output == "The result is 20."
    assert result.model_calls == 3
    assert result.tool_rounds == 2
    assert result.tool_calls == 2
    assert result.usage.input_tokens == 60
    assert result.usage.output_tokens == 8
    assert result.usage.cache_read_tokens == 5
    assert result.usage.cache_write_tokens == 5
    assert [_, _, _] = result.model_attempts
    assert Enum.map(result.model_attempts, & &1.prompt_cache.read_tokens) == [3, 0, 2]
    assert Enum.all?(result.model_attempts, &(not &1.prompt_cache.requested))

    assert Enum.map(result.model_attempts, & &1.outcome.usage.tool_use_input_tokens) == [2, 0, 3]
    assert Enum.map(result.model_attempts, &Map.get(&1.outcome.usage, :reasoning_cost, 0)) == [0.03, 0, 0.02]
    assert result.usage.tool_use_input_tokens == 5
    assert_in_delta result.usage.reasoning_cost, 0.05, 1.0e-9

    assert [outcome] = Jido.Thread.filter_by_kind(agent.state.session.thread, :ai_request_outcome)
    assert outcome.payload["usage"]["tool_use_input_tokens"] == 5
    assert_in_delta outcome.payload["usage"]["reasoning_cost"], 0.05, 1.0e-9

    messages =
      agent.state.session.thread.entries
      |> Enum.filter(&(&1.kind == :ai_message))
      |> Enum.map(& &1.payload["role"])

    assert messages == ["user", "assistant", "tool", "assistant", "tool", "assistant"]
  end

  @tag obligation: "jido.ai.react.I9"
  @tag :tmp_dir
  test "a large caller-owned Session fits when a terminal decision carries the Turn once", %{tmp_dir: path} do
    {_instance, server, _persistence, _address} = start_persisted_agent(path, "terminal-payload")

    session =
      Jido.Session.new()
      |> Projection.observe(:ai_tool_attempt, %{items: List.duplicate(0, 18_000)})

    expect(ReqLLM, :generate_text, fn model, context, _options ->
      assert List.last(context.messages).role == :user
      {:ok, response(model, context, "Completed.", "terminal-payload")}
    end)

    signal = SimpleAgent.request_signal!(%{input: "Complete the request"})
    context = %{jido_ai_session: Jido.Session.encode(session)}

    assert {:ok, %{status: :committed, reply: %{data: data}}} =
             Server.call(server, signal, context: context, timeout: 30_000)

    assert %{status: :completed, output: "Completed.", session_entries: entries} = data

    kinds =
      Enum.map(entries, fn entry ->
        assert {:ok, decoded} = Jido.Thread.Entry.decode(entry)
        decoded.kind
      end)

    assert kinds == [:ai_message, :ai_model_attempt, :ai_message, :ai_request_outcome]

    assert Server.snapshot(server).agent.state.session == nil
  end

  test "eight sequential tool rounds keep bounded Runic identity state" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    expect(ReqLLM, :generate_text, 9, fn model, context, _options ->
      call = Agent.get_and_update(calls, fn count -> {count + 1, count + 1} end)

      if call <= 8 do
        tool_calls = [
          ReqLLM.ToolCall.new(
            "round-#{call}",
            "add",
            Jason.encode!(%{left: call, right: call + 1})
          )
        ]

        {:ok, tool_response(model, context, tool_calls, "round-#{call}")}
      else
        assert Enum.count(ReqLLM.Context.to_list(context)) == 18
        {:ok, response(model, context, "Eight rounds completed.", "round-final")}
      end
    end)

    agent = SimpleAgent.instantiate!(id: "eight-round-agent")

    assert {:ok, result, _agent} =
             run(agent, %{
               input: "Use eight distinct tool rounds",
               limits: %{model_calls: 16, tool_rounds: 8, tool_calls: 8}
             })

    assert result.status == :completed
    assert result.model_calls == 9
    assert result.tool_rounds == 8
    assert result.tool_calls == 8
  end

  test "eight rounds with large tool results retain compact attempt snapshots" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)
    input = "local-only-"

    expect(ReqLLM, :generate_text, 9, fn model, context, _options ->
      round = Agent.get_and_update(calls, &{&1, &1 + 1})

      if round > 0 do
        tool = context.messages |> Enum.reverse() |> Enum.find(&(&1.role == :tool))
        assert tool.metadata.tool_output["content"] =~ input
      end

      if round < 8 do
        call = ReqLLM.ToolCall.new("large-#{round}", "large_output", "{}")
        {:ok, tool_response(model, context, [call], "large-#{round}")}
      else
        {:ok, response(model, context, "Done.", "large-final")}
      end
    end)

    agent = LargeOutputAgent.instantiate!(id: "large-eight-rounds")
    params = %{input: "Read eight results", limits: %{model_calls: 9, tool_rounds: 8, tool_calls: 8}}

    assert {:ok, %{status: :completed, tool_rounds: 8, model_attempts: attempts}, _agent} =
             run_as(LargeOutputAgent, agent, params)

    assert Enum.count(attempts) == 9

    for %{context: %{before: before, after: completed}} <- attempts,
        snapshot <- [before, completed] do
      refute snapshot =~ input
      assert byte_size(snapshot) < 6_000
    end
  end

  @tag :tmp_dir
  test "small tool results complete across consecutive durable Turns", %{tmp_dir: path} do
    legacy_snapshot =
      JSON.encode!(%{
        type: "jido.ai.context.snapshot",
        version: 1,
        request: %{context: %{messages: [%{metadata: %{tool_output: String.duplicate("legacy ", 10_000)}}]}}
      })

    legacy_context = %{format: "jido.ai.context.snapshot+json", before: legacy_snapshot, after: legacy_snapshot}
    session = Projection.observe(Jido.Session.new(), :ai_model_attempt, %{context: legacy_context})

    {_instance, server, _persistence, _address} =
      start_persisted_agent(path, "attempt-growth", state: %{session: session})

    {:ok, calls} = Agent.start_link(fn -> 0 end)

    expect(ReqLLM, :generate_text, 32, fn model, context, _options ->
      call = Agent.get_and_update(calls, &{&1, &1 + 1})
      id = "small-#{call}"

      if rem(call, 4) < 3 do
        tool_call = ReqLLM.ToolCall.new(id, "add", JSON.encode!(%{left: call, right: 1}))
        {:ok, tool_response(model, context, [tool_call], id)}
      else
        {:ok, response(model, context, "Done.", id)}
      end
    end)

    for turn <- 1..8 do
      signal = SimpleAgent.request_signal!(%{input: "Turn #{turn}"})

      assert {:ok, %{status: :committed, reply: %{data: %{tool_rounds: 3}}}} =
               server |> Server.submit(signal) |> Server.await(15_000)
    end

    session = Server.snapshot(server).agent.state.session
    attempts = Jido.Thread.filter_by_kind(session.thread, :ai_model_attempt)
    assert [%{payload: %{"context" => %{"before" => ^legacy_snapshot}}} | new_attempts] = attempts
    assert Enum.count(new_attempts) == 32
  end

  test "a DateTime tool value completes the next ReAct model round" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    expect(ReqLLM, :generate_text, 2, fn model, context, _options ->
      case Agent.get_and_update(calls, fn count -> {count + 1, count + 1} end) do
        1 ->
          tool_calls = [ReqLLM.ToolCall.new("datetime-1", "react_datetime_tool", ~s({}))]
          {:ok, tool_response(model, context, tool_calls, "datetime-tool")}

        2 ->
          assert roles(context) == [:system, :user, :assistant, :tool]
          {:ok, response(model, context, "The instant is available.", "datetime-final")}
      end
    end)

    agent = DateTimeAgent.instantiate!(id: "datetime-agent")

    assert {:ok, result, _agent} =
             run_as(DateTimeAgent, agent, %{input: "Get the instant"})

    assert result.status == :completed
    assert result.model_calls == 2
    assert result.tool_rounds == 1
  end

  test "the hard model-call budget stops a continued tool loop before another provider call" do
    expect(ReqLLM, :generate_text, fn model, context, _options ->
      calls = [ReqLLM.ToolCall.new("budget-add", "add", ~s({"left":2,"right":3}))]
      {:ok, tool_response(model, context, calls, "budget-tool")}
    end)

    agent = SimpleAgent.instantiate!(id: "model-budget-agent")

    assert {:ok, result, agent} =
             run(agent, %{input: "Add 2 and 3", limits: %{model_calls: 1}})

    assert result.status == :blocked
    assert result.reason_code == :limits
    assert result.reason == "maximum model calls reached"
    assert result.model_calls == 1
    assert result.tool_rounds == 1
    assert result.tool_calls == 1
    assert %Jido.Session{} = agent.state.session
    assert {:ok, []} = Projection.messages(agent.state.session)
  end

  test "the total tool-call budget blocks a later tool batch before it executes" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    expect(ReqLLM, :generate_text, 2, fn model, context, _options ->
      case Agent.get_and_update(calls, fn count -> {count + 1, count + 1} end) do
        1 ->
          tool_calls = [ReqLLM.ToolCall.new("budget-add", "add", ~s({"left":2,"right":3}))]
          {:ok, tool_response(model, context, tool_calls, "first-tool")}

        2 ->
          tool_calls = [ReqLLM.ToolCall.new("budget-multiply", "multiply", ~s({"left":5,"right":4}))]
          {:ok, tool_response(model, context, tool_calls, "second-tool")}
      end
    end)

    agent = SimpleAgent.instantiate!(id: "tool-budget-agent")

    assert {:ok, result, agent} =
             run(agent, %{input: "Use two tool rounds", limits: %{tool_calls: 1}})

    assert result.status == :blocked
    assert result.reason_code == :limits
    assert result.reason == "maximum tool calls reached"
    assert result.model_calls == 2
    assert result.tool_rounds == 1
    assert result.tool_calls == 1
    assert %Jido.Session{} = agent.state.session
    assert {:ok, []} = Projection.messages(agent.state.session)
  end

  test "request tool selection stays below the Agent allowlist" do
    expect(ReqLLM, :generate_text, fn model, context, options ->
      assert Enum.map(options[:tools], & &1.name) == ["add"]
      refute Keyword.has_key?(options, :tool_choice)
      {:ok, response(model, context, "No tool needed.", "selected-tools")}
    end)

    agent = SimpleAgent.instantiate!(id: "selected-tools-agent")

    assert {:ok, result, _agent} =
             run(agent, %{
               input: "Answer without a tool",
               tool_policy: %{visible: ["add"], reason: "only arithmetic addition is relevant"}
             })

    assert result.status == :completed
  end

  test "semantic required tool policy relaxes after one tool batch" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    expect(ReqLLM, :generate_text, 2, fn model, context, options ->
      case Agent.get_and_update(calls, fn count -> {count + 1, count + 1} end) do
        1 ->
          assert options[:tool_choice] == :required
          assert Enum.map(options[:tools], & &1.name) == ["add"]
          tool_calls = [ReqLLM.ToolCall.new("required-add", "add", ~s({"left":2,"right":3}))]
          {:ok, tool_response(model, context, tool_calls, "required-tool")}

        2 ->
          assert options[:tool_choice] == :auto
          {:ok, response(model, context, "The result is 5.", "required-final")}
      end
    end)

    agent = SimpleAgent.instantiate!(id: "required-tool-agent")

    assert {:ok, result, _agent} =
             run(agent, %{
               input: "Add 2 and 3",
               options: %{tool_choice: :none},
               tool_policy: %{visible: ["add"], requirement: :required}
             })

    assert result.status == :completed
    assert result.tool_calls == 1
  end

  test "disabled tool policy sends no definitions and forbids provider tool use" do
    expect(ReqLLM, :generate_text, fn model, context, options ->
      refute Keyword.has_key?(options, :tools)
      assert options[:tool_choice] == :none
      {:ok, response(model, context, "Tools are disabled.", "disabled-tools")}
    end)

    agent = SimpleAgent.instantiate!(id: "disabled-tools-agent")

    assert {:ok, result, _agent} =
             run(agent, %{
               input: "Answer without tools",
               tool_policy: %{requirement: :disabled}
             })

    assert result.status == :completed
  end

  test "token budget stops tool work after the model call that consumes it" do
    reject(&Tools.Add.run/2)

    expect(ReqLLM, :generate_text, fn model, context, _options ->
      tool_calls = [ReqLLM.ToolCall.new("token-add", "add", ~s({"left":2,"right":3}))]
      {:ok, tool_response(model, context, tool_calls, "token-budget", usage(12, 3, 0, 0))}
    end)

    agent = SimpleAgent.instantiate!(id: "token-budget-agent")

    assert {:ok, result, _agent} =
             run(agent, %{input: "Add 2 and 3", limits: %{total_tokens: 10}})

    assert result.status == :blocked
    assert result.reason_code == :limits
    assert result.reason == "maximum total tokens reached"
    assert result.tool_calls == 0
    assert result.usage.total_tokens == 15
    assert result.budget.limits.total_tokens == 10
  end

  test "elapsed budget becomes the provider whole-call timeout" do
    expect(ReqLLM, :generate_text, fn model, context, options ->
      assert options[:total_timeout] > 0
      assert options[:total_timeout] <= 1_000
      {:ok, response(model, context, "Within time.", "elapsed-budget")}
    end)

    agent = SimpleAgent.instantiate!(id: "elapsed-budget-agent")

    assert {:ok, result, _agent} =
             run(agent, %{input: "Answer quickly", limits: %{elapsed_ms: 1_000}})

    assert result.status == :completed
    assert result.budget.limits.elapsed_ms == 1_000
  end

  test "large local Action values become bounded model content" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    expect(ReqLLM, :generate_text, 2, fn model, context, _options ->
      case Agent.get_and_update(calls, fn count -> {count + 1, count + 1} end) do
        1 ->
          tool_calls = [ReqLLM.ToolCall.new("large-1", "large_output", ~s({}))]
          {:ok, tool_response(model, context, tool_calls, "large-tool")}

        2 ->
          tool_result = context |> ReqLLM.Context.to_list() |> List.last()

          assert tool_result.metadata.tool_output == %{
                   "status" => "truncated",
                   "message" => "tool result exceeded the model-content limit",
                   "original_bytes" => 11_014,
                   "max_bytes" => 256
                 }

          {:ok, response(model, context, "The local result was too large.", "large-final")}
      end
    end)

    agent = LargeOutputAgent.instantiate!(id: "large-output-agent")

    assert {:ok, result, agent} =
             run_as(
               LargeOutputAgent,
               agent,
               %{input: "Return the value", limits: %{tool_output_bytes: 256}}
             )

    assert result.status == :completed

    tool_entry =
      Enum.find(agent.state.session.thread.entries, fn entry ->
        entry.kind == :ai_message and entry.payload["role"] == "tool"
      end)

    refute Jason.encode!(tool_entry.payload) =~ "local-only-local-only"
  end

  describe "per-attempt context" do
    setup :register_ticket

    @tag obligation: ["jido.ai.react.I11", "jido.ai.react.I12"]
    test "only the second request gets the context hint and both tool results stay paired" do
      expect(ReqLLM, :generate_text, 3, fn model, context, _ ->
        assert for(%{role: :user} = msg <- context.messages, do: message_text(msg)) == ["Use the reference"]
        hints = Enum.count(context.messages, &(message_text(&1) == "Use exact case."))

        case for(%{role: :tool} = msg <- context.messages, do: {msg.tool_call_id, msg.metadata.tool_output}) do
          [] ->
            assert hints == 0
            {:ok, tool_response(model, context, [ticket("a", "abcd")], "refuse")}

          [{"a", %{"error" => %{"type" => "tool_call_rejected"}}}] ->
            assert hints == 1
            {:ok, tool_response(model, context, [ticket("b", "abcD")], "retry")}

          [{"a", _}, {"b", %{"used" => "abcD"}}] ->
            assert hints == 0
            {:ok, response(model, context, "Done", "done")}
        end
      end)

      source = ContextAgent.instantiate!(id: "selected")
      assert {:ok, reply, agent} = run_as(ContextAgent, source, %{input: "Use the reference"})
      assert %{status: :completed, model_calls: 3, tool_rounds: 2, tool_calls: 2, tool_errors: 1} = reply
      assert Enum.map(reply.tool_attempts, & &1.tool_call_id) == ["a", "b"]

      for {attempt, call} <- Enum.with_index(reply.model_attempts, 1) do
        snapshot = Jido.AI.Context.Snapshot.decode!(attempt.context.before)
        operation = "react-context:#{inspect(ContextAgent)}:#{call}"
        assert %{"before_digest" => before, "after_digest" => after_digest} = snapshot["operations"][operation]
        assert before != after_digest == (call == 2)
      end

      for call <- 1..3, do: assert_received({:prepared, ^call})
      refute_received {:prepared, _}
      assert_received {:checked_answer, "Done"}
      assert_received {:ran, "abcD"}
      refute_received {:ran, _}
      assert source.state.session == nil
      assert {:ok, messages} = Projection.messages(agent.state.session)
      refute inspect(messages) =~ "Use exact case."
      assert Enum.map(messages, & &1.role) == [:user, :assistant, :tool, :assistant, :tool, :assistant]
    end

    @tag obligation: "jido.ai.react.I12"
    test "a provider retry gets a fresh transform and a single copy of the prompt" do
      calls = :atomics.new(1, [])

      expect(ReqLLM, :generate_text, 2, fn model, context, _ ->
        call = :atomics.add_get(calls, 1, 1)
        assert for(%{role: :user} = msg <- context.messages, do: message_text(msg)) == ["Retry"]
        assert Enum.count(context.messages, &(message_text(&1) == "Use exact case.")) == call - 1

        case call do
          1 -> {:error, :timeout}
          2 -> {:ok, response(model, context, "Done", "retry-complete")}
        end
      end)

      agent = ContextAgent.instantiate!(id: "context-retry")
      assert {:ok, reply, saved} = run_as(ContextAgent, agent, %{input: "Retry", limits: %{retries: 1}})
      assert %{status: :completed, model_calls: 2, retries: 1, tool_calls: 0} = reply
      assert_received {:prepared, 1}
      assert_received {:prepared, 2}
      refute_received {:prepared, _}

      assert {:ok, [%{role: :user, content: "Retry"}, %{role: :assistant, content: "Done"}]} =
               Projection.messages(saved.state.session)
    end

    @tag obligation: "jido.ai.react.I12"
    test "an invalid context stops before the provider call" do
      reject(&ReqLLM.generate_text/3)
      agent = ContextAgent.instantiate!(id: "invalid-context")
      assert {:error, _} = run_as(ContextAgent, agent, %{input: "Invalid"})
      assert_received {:prepared, 1}
    end

    @tag obligation: ["jido.ai.react.I5", "jido.ai.react.I7", "jido.ai.react.I11", "jido.ai.react.I12"]
    test "context preparation keeps cycle repair and tool limits" do
      expect(ReqLLM, :generate_text, 3, fn model, context, _ ->
        round = Enum.count(context.messages, &(&1.role == :tool))
        if round == 2, do: assert(message_text(List.last(context.messages)) =~ "tool calls repeated")
        {:ok, tool_response(model, context, [ticket("same-#{round}", "abcd")], "repeat")}
      end)

      source = ContextAgent.instantiate!(id: "context-cycle")
      assert {:ok, reply, _} = run_as(ContextAgent, source, %{input: "Repeat", limits: %{tool_calls: 2}})
      assert %{status: :blocked, reason_code: :limits, tool_calls: 2, tool_cycles: cycles} = reply
      assert cycles > 0
      refute_received {:ran, _}
    end

    @tag :tmp_dir
    @tag obligation: ["jido.ai.react.I3", "jido.ai.react.I10", "jido.ai.react.I12"]
    test "review resumes the Agent context policy and the output guard still blocks text", c do
      {_, server, _, _} = start_persisted_agent(c.tmp_dir, "context-review", [], ContextAgent)

      expect(ReqLLM, :generate_text, fn model, context, _ ->
        {:ok, tool_response(model, context, [ticket("review", "lookup")], "review")}
      end)

      request = ContextAgent.request_signal!(%{input: "Check", review_tools: true, limits: %{retries: 0}})
      pending = Server.submit(server, request)
      wait = waiting(server)
      assert {:ok, %{status: :waiting}} = Server.await(pending)
      assert_received {:prepared, 1}
      refute_received {:ran, _}

      expect(ReqLLM, :generate_text, fn model, context, _ ->
        assert message_text(hd(context.messages)) == "Use exact case."
        assert List.last(context.messages).tool_call_id == "review"
        {:ok, response(model, context, "Do not show", "done")}
      end)

      approval = Jido.Signal.new!("jido.ai.review.approved", review_match(wait, "approved"), source: "/tests")
      assert {:ok, %{status: :committed, reply: %{data: reply}}} = Server.call(server, approval)
      assert %{status: :blocked, reason_code: :output, output: "", model_calls: 2, tool_calls: 1} = reply
      assert_received {:ran, "lookup"}
      assert_received {:prepared, 2}
      assert_received {:checked_answer, "Do not show"}
      refute_received {:prepared, _}
    end
  end

  describe "recoverable tool rejection" do
    setup :register_ticket

    for policy <- [%{}, %{execution: :sequential}] do
      @tag obligation: "jido.ai.react.I11"
      test "a mixed batch with #{inspect(policy)} returns ordered safe errors and a corrected call runs once" do
        check_mixed_batch(unquote(Macro.escape(policy)))
      end
    end

    defp check_mixed_batch(policy) do
      handler = make_ref()

      :ok =
        :telemetry.attach_many(
          handler,
          Jido.Telemetry.AI.events(),
          fn event, measurements, meta, pid ->
            if :erlang.term_to_binary({measurements, meta}) =~ "private-", do: send(pid, {:leak, event})
            if event == [:jido, :ai, :tool, :result], do: send(pid, {:observed, meta})
          end,
          self()
        )

      on_exit(fn -> :telemetry.detach(handler) end)

      expect(ReqLLM, :generate_text, 3, fn model, context, _ ->
        refute :erlang.term_to_binary(context) =~ "private-"
        tools = for %{role: :tool} = msg <- context.messages, do: {msg.tool_call_id, msg.metadata.tool_output}

        case tools do
          [] ->
            calls = [ticket("a", "lookup"), ticket("b", "abcd"), ticket("c", "secret"), ticket("d", "failed")]
            {:ok, tool_response(model, context, calls, "mixed")}

          [_, _, _, _] ->
            assert [
                     {"a", %{"ref" => "abcD"}},
                     {"b", %{"error" => %{"type" => "tool_call_rejected", "retryable" => true}}},
                     {"c", %{"error" => %{"type" => "tool_result_withheld", "retryable" => false}}},
                     {"d", %{"error" => %{"type" => "tool_result_withheld"}}}
                   ] = tools

            {:ok, tool_response(model, context, [ticket("fixed", "abcD")], "corrected")}

          _ ->
            assert {"fixed", %{"used" => "abcD"}} = List.last(tools)
            {:ok, response(model, context, "Done", "done")}
        end
      end)

      agent = TicketAgent.instantiate!(id: "mixed")
      assert {:ok, reply, agent} = run_as(TicketAgent, agent, %{input: "Use the reference", tool_policy: policy})
      assert %{status: :completed, tool_calls: 5, tool_errors: 3, retries: 0} = reply
      assert Enum.map(reply.tool_attempts, & &1.tool_call_id) == ~w(a b c d fixed)
      assert Enum.all?(reply.tool_attempts, &(&1.tool_name == "ticket"))
      refute :erlang.term_to_binary({reply, agent.state.session}) =~ "private-"
      assert_received {:ran, "lookup"}
      assert_received {:ran, "secret"}
      assert_received {:ran, "failed"}
      assert_received {:ran, "abcD"}
      refute_received {:ran, _}
      refute_received {:checked_result, "b"}
      refute_received {:leak, _}

      for {id, stage, status} <- [{"b", :tool_call, :skipped}, {"c", :tool_result, :ok}, {"d", :tool_result, :error}] do
        assert_received {:observed, %{tool_call_id: ^id, rejection_stage: ^stage, execution_status: ^status} = meta}
        refute Map.has_key?(meta, :reason)
        refute Map.has_key?(meta, :error)
      end
    end

    @tag obligation: "jido.ai.react.I11"
    test "a rejected call counts toward cycle detection and the call budget" do
      expect(ReqLLM, :generate_text, 3, fn model, context, _ ->
        count = Enum.count(context.messages, &(&1.role == :tool))
        if count == 2, do: assert(message_text(List.last(context.messages)) =~ "tool calls repeated")
        {:ok, tool_response(model, context, [ticket("bad-#{count}", "abcd")], "repeat")}
      end)

      agent = TicketAgent.instantiate!(id: "repeated")
      assert {:ok, reply, _} = run_as(TicketAgent, agent, %{input: "Repeat", limits: %{tool_calls: 2}})
      assert %{status: :blocked, reason_code: :limits, tool_calls: 2, tool_errors: 2, retries: 0} = reply
      assert reply.tool_cycles >= 1
      refute_received {:ran, _}
    end

    @tag obligation: "jido.ai.react.I11"
    test "schema and authorization failures still stop a mixed batch before any guard" do
      for invalid <- [ReqLLM.ToolCall.new("bad", "ticket", "{}"), ReqLLM.ToolCall.new("bad", "hidden", "{}")] do
        expect(ReqLLM, :generate_text, fn model, context, _ ->
          {:ok, tool_response(model, context, [ticket("ok", "lookup"), invalid], "invalid")}
        end)

        agent = TicketAgent.instantiate!(id: "invalid")

        assert {:ok, %{status: :blocked, reason_code: :output, tool_calls: 0}, _} =
                 run_as(TicketAgent, agent, %{input: "Check", limits: %{retries: 0}})

        refute_received {:checked_call, _}
        refute_received {:ran, _}
      end
    end

    for policy <- [%{}, %{review_scope: :call, execution: :sequential, on_denial: :continue}] do
      @tag :tmp_dir
      @tag obligation: "jido.ai.react.I11"
      test "review with #{inspect(policy)} precedes the saved guard and a rejected call never executes", c do
        check_review_guard(c, unquote(Macro.escape(policy)))
      end
    end

    defp check_review_guard(c, policy) do
      {_, server, _, _} = start_persisted_agent(c.tmp_dir, "reject-review", [], TicketAgent)

      expect(ReqLLM, :generate_text, fn model, context, _ ->
        {:ok, tool_response(model, context, [ticket("review", "abcd")], "review")}
      end)

      request = TicketAgent.request_signal!(%{input: "Check", review_tools: true, tool_policy: policy})
      pending = Server.submit(server, request)
      wait = waiting(server)
      assert {:ok, %{status: :waiting}} = Server.await(pending)
      refute_received {:checked_call, _}

      expect(ReqLLM, :generate_text, fn model, context, _ ->
        assert List.last(context.messages).metadata.tool_output["error"]["type"] == "tool_call_rejected"
        {:ok, response(model, context, "Check your reference.", "done")}
      end)

      approval = Jido.Signal.new!("jido.ai.review.approved", review_match(wait, "approved"), source: "/tests")
      assert {:ok, %{status: :committed, reply: %{data: reply}}} = Server.call(server, approval)
      assert [%{review: %{status: :approved}, execution_status: :skipped}] = reply.tool_attempts
      assert_received {:checked_call, "abcd"}
      refute_received {:ran, _}
    end

    @tag :tmp_dir
    @tag obligation: "jido.ai.react.I11"
    test "restart reuses safe receipts with new provider IDs and delivers the effect once", c do
      {instance, server, store, address} = start_persisted_agent(c.tmp_dir, "guard-replay", [], TicketAgent)
      activation = Jido.Test.AgentServer.Assertions.activation(server)
      calls = start_supervised!({Agent, fn -> 0 end})
      parent = self()

      expect(ReqLLM, :generate_text, 4, fn model, context, _ ->
        round = Agent.get_and_update(calls, &{&1 + 1, &1 + 1})
        refute :erlang.term_to_binary(context) =~ "private-"

        if round in [1, 3] do
          batch = [ticket("skip-#{round}", "abcd"), ticket("send-#{round}", "send")]
          {:ok, tool_response(model, context, batch, "tools-#{round}")}
        else
          assert ["skip-#{round - 1}", "send-#{round - 1}"] ==
                   for(%{role: :tool} = msg <- context.messages, do: msg.tool_call_id)

          if round == 2 do
            monitor = Process.monitor(server)
            send(parent, :receipts_saved)

            receive do
              {:DOWN, ^monitor, :process, ^server, :killed} -> exit(:shutdown)
            after
              15_000 -> flunk("The AgentServer did not stop")
            end
          end

          {:ok, response(model, context, "Done", "done")}
        end
      end)

      pending = Server.submit(server, TicketAgent.request_signal!(%{input: "Send"}), result_handoff: true)
      assert_receive :receipts_saved, 5_000
      assert {:ok, records, nil} = Jido.Persistence.Store.scan(store, "jido:execution:", limit: 256)
      assert Enum.any?(records, fn {_key, data} -> data =~ "tool_result_withheld" end)
      refute Enum.any?(records, fn {_key, data} -> data =~ "private-" end)
      Process.exit(server, :kill)
      assert {:error, %Jido.Error.ExecutionError{}} = Server.await(pending)
      restored = Jido.Test.AgentServer.Assertions.replacement(activation, server, timeout: 10_000)
      assert {:ok, %{last_outcome: %{committed?: true}}} = Server.quiesce(restored, timeout: 10_000)
      assert {:ok, %{reply: %{data: reply}}} = Jido.turn_result(instance, address, pending.turn_id)

      assert [
               %{tool_call_id: "skip-3", execution_status: :skipped, effects_count: 0},
               %{tool_call_id: "send-3", execution_status: :ok, effects_count: 1}
             ] = reply.tool_attempts

      refute :erlang.term_to_binary(reply) =~ "private-"
      assert_received {:checked_call, "abcd"}
      assert_received {:checked_call, "send"}
      assert_received {:checked_result, "send-1"}
      assert_received {:ran, "send"}
      assert_receive {:signal, %{type: "ticket.sent"}}, 1_000
      refute_received {:signal, %{type: "ticket.sent"}}
      refute_received {:checked_call, _}
      refute_received {:checked_result, _}
      refute_received {:ran, _}
    end

    @tag obligation: "jido.ai.react.I11"
    test "a failed result guard stops the turn without replaying the tool" do
      expect(ReqLLM, :generate_text, fn model, context, _ ->
        {:ok, tool_response(model, context, [ticket("after", "fail-result")], "terminal")}
      end)

      agent = TicketAgent.instantiate!(id: "terminal-result")
      assert {:error, error} = run_as(TicketAgent, agent, %{input: "Check"})
      assert inspect(error) =~ "tool_guard_failed"
      assert_received {:ran, "fail-result"}
      refute_received {:ran, _}
    end

    @tag obligation: "jido.ai.react.I11"
    test "errors, invalid decisions, crashes and effects stop the turn" do
      for ref <- ~w(invalid-input invalid-output fail bad crash effect), policy <- [%{}, %{execution: :sequential}] do
        calls = [ticket("terminal", ref)]
        calls = if policy[:execution], do: calls ++ [ticket("later", "send")], else: calls

        expect(ReqLLM, :generate_text, fn model, context, _ ->
          {:ok, tool_response(model, context, calls, "terminal")}
        end)

        agent = TicketAgent.instantiate!(id: "terminal-#{ref}")
        assert {:error, error} = run_as(TicketAgent, agent, %{input: "Check", tool_policy: policy})
        assert inspect(error) =~ "tool_guard_failed"
        refute inspect(error) =~ "private-crash"
        refute_received {:ran, _}
        refute_received {:checked_call, "invalid-input"}
      end
    end
  end

  defp register_ticket(_context) do
    Process.register(self(), Ticket)
    :ok
  end

  defp ticket(id, ref), do: ReqLLM.ToolCall.new(id, "ticket", JSON.encode!(%{ref: ref}))

  defp usage(input, output, cache_read, cache_write) do
    %{
      input_tokens: input,
      output_tokens: output,
      cache_read_tokens: cache_read,
      cache_write_tokens: cache_write,
      input_includes_cached: true
    }
  end
end
