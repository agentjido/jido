defmodule Jido.AI.ModelExecution.CallModelContractTest do
  use Covenant.Case, component: "jido.ai.model_execution", async: false

  import Mimic

  alias Jido.AI.{Context, Usage}
  alias Jido.AI.Reasoning.Actions.CallModel
  alias Jido.Plugin.InferenceRecording

  setup :set_mimic_global
  setup :verify_on_exit!

  @tag obligation: "jido.ai.model_execution.I4"
  test "missing measurements and actual zero usage remain distinct" do
    for {usage, available} <- [{nil, false}, {%{}, false}, {%{input_tokens: 0, output_tokens: 0}, true}] do
      expect(ReqLLM, :generate_text, fn model, context, _ ->
        {:ok, %{response(model, context) | usage: usage}}
      end)

      assert {:ok, %{outcome: outcome}} = CallModel.run(%{turn: turn("contract:ok"), context: model_context()}, %{})
      assert outcome.usage_available == available
      assert outcome.usage.total_tokens == 0
    end
  end

  @tag obligation: "jido.ai.model_execution.I4"
  test "bound attempts never call a three-argument client including on fallback" do
    reject(&ReqLLM.generate_text/3)
    reject(&ReqLLM.stream_text/3)

    for stream <- [false, true] do
      bound =
        turn("contract:ok",
          stream: stream,
          models: ["contract:ok", "contract:other"],
          model_index: 1,
          inference_binding: {"work", 2}
        )

      assert {:ok, %{outcome: %{status: :error, usage_available: false}}} =
               CallModel.run(%{turn: bound, context: model_context()}, %{})
    end
  end

  @tag obligation: "jido.ai.model_execution.I4"
  test "a resume that requires a missing binding cannot use an unbound recording" do
    expect(ReqLLM, :generate_text, fn model, context, _ -> {:ok, response(model, context)} end)

    run = fn session, context ->
      saved = turn("contract:ok", model_calls: 1)
      context = InferenceRecording.bind(context, session, "resume")
      CallModel.run(%{turn: saved, context: model_context()}, context)
    end

    assert {:ok, {:ok, %{outcome: %{status: :ok}}}, tape} = InferenceRecording.record(&run.(&1, %{}))
    context = %{jido_ai_inference_binding: {"work", 2}}
    assert {:error, {:request_mismatch, [:options]}} = InferenceRecording.replay(tape, &run.(&1, context))
  end

  @tag obligation: "jido.ai.model_execution.I1"
  test "replay preserves the category and retry decision for provider failures" do
    failure = fn status -> ReqLLM.Error.API.Request.exception(status: status, reason: "private provider response") end

    for {reason, category, retryable} <- [
          {failure.(400), :provider_error, false},
          {failure.(408), :provider_error, true},
          {failure.(429), :rate_limit, true},
          {failure.(503), :unavailable, true},
          {%Req.TransportError{reason: :econnrefused}, :provider_error, true},
          {"private provider response: rate quota exhausted", :rate_limit, false}
        ] do
      expect(ReqLLM, :generate_text, fn _, _, _ -> {:error, reason} end)

      run = fn session ->
        context = InferenceRecording.bind(%{}, session, "retry")

        assert {:ok, %{outcome: outcome}} =
                 CallModel.run(%{turn: turn("contract:retry"), context: model_context()}, context)

        {outcome.category, outcome.retryable}
      end

      assert {:ok, {^category, ^retryable}, tape} = InferenceRecording.record(run)
      json = Jason.encode!(tape)
      refute json =~ "private provider response"
      assert {:ok, {^category, ^retryable}} = InferenceRecording.replay(Jason.decode!(json), run)
    end
  end

  @tag obligation: "jido.ai.model_execution.I7"
  test "one attempt ID links model boundaries, ReqLLM and the normalized outcome" do
    alias Jido.Telemetry.AI, as: Telemetry

    assert :ok = Supervisor.terminate_child(Jido.Test.Host, Telemetry)
    on_exit(fn -> Supervisor.restart_child(Jido.Test.Host, Telemetry) end)

    handler = {__MODULE__, self()}
    owner = self()

    assert :ok =
             :telemetry.attach_many(
               handler,
               Telemetry.model_events(),
               fn event, measurements, metadata, _config ->
                 send(owner, {List.last(event), measurements, metadata})
               end,
               nil
             )

    on_exit(fn -> :telemetry.detach(handler) end)

    stub(ReqLLM, :generate_text, fn model, context, options ->
      extra = get_in(options, [:telemetry, :extra_metadata])
      assert extra.fixture == "preserved"
      assert %{model_attempt_id: id, turn_id: "turn-1"} = extra.jido_model_attempt

      Task.async(fn ->
        :telemetry.execute([:req_llm, :request, :start], %{}, %{request_id: "req-#{id}", extra_metadata: extra})
      end)
      |> Task.await()

      case model do
        "contract:ok" -> {:ok, response(model, context)}
        "contract:error" -> {:error, :provider_overloaded}
      end
    end)

    ids =
      for status <- [:ok, :error] do
        turn = turn("contract:#{status}", options: %{telemetry: %{extra_metadata: %{fixture: "preserved"}}})

        assert {:ok, %{context: context, outcome: %{model_attempt_id: id, req_llm_request_id: request_id}}} =
                 CallModel.run(%{turn: turn, context: model_context()}, %{turn_id: "turn-1"})

        refute get_in(context.request.options, [:telemetry, :extra_metadata, :jido_request_alias])

        assert is_binary(id)
        assert request_id == "req-#{id}"
        assert_receive {:start, _, %{model_attempt_id: ^id, turn_id: "turn-1"}}
        assert_receive {:context_ready, %{duration: context_duration}, %{model_attempt_id: ^id}}
        assert_receive {:stop, %{duration: duration}, %{model_attempt_id: ^id, status: ^status}}
        assert context_duration >= 0 and duration >= context_duration
        id
      end

    assert Enum.uniq(ids) == ids
  end

  @tag obligation: ["jido.ai.model_execution.I1", "jido.ai.model_execution.I5"]
  test "model errors keep stable categories, retryability, and safe messages" do
    errors = %{
      "contract:timeout" => ReqLLM.Error.API.Timeout.exception(kind: :total, timeout: 10),
      "contract:rate" => ReqLLM.Error.API.Request.exception(reason: "limited", status: 429),
      "contract:unavailable" => ReqLLM.Error.API.Request.exception(reason: "down", status: 503),
      "contract:request" => ReqLLM.Error.API.Request.exception(reason: "bad", status: 400),
      "contract:retryable" => ReqLLM.Error.API.Request.exception(reason: "retry", retryable: true),
      "contract:cause" =>
        ReqLLM.Error.API.Request.exception(
          reason: "transport",
          cause: %Req.TransportError{reason: :econnrefused}
        ),
      "contract:stream" => ReqLLM.Error.API.Stream.exception(reason: "closed", cause: :closed),
      "contract:overloaded" => :provider_overloaded,
      "contract:string" => "plain failure",
      "contract:tuple" => {:provider, :down},
      "contract:unknown" => %{private: self()}
    }

    stub(ReqLLM, :generate_text, fn model, _context, _options ->
      {:error, Map.fetch!(errors, model)}
    end)

    expected = [
      {"contract:timeout", :timeout, true},
      {"contract:rate", :rate_limit, true},
      {"contract:unavailable", :unavailable, true},
      {"contract:request", :provider_error, false},
      {"contract:retryable", :provider_error, true},
      {"contract:cause", :provider_error, true},
      {"contract:stream", :provider_error, true},
      {"contract:overloaded", :overloaded, true},
      {"contract:string", :provider_error, false},
      {"contract:tuple", :provider_error, false},
      {"contract:unknown", :provider_error, false}
    ]

    outcomes =
      Map.new(expected, fn {model, category, retryable} ->
        assert {:ok, %{turn: next_turn, context: context, outcome: outcome}} =
                 CallModel.run(%{turn: turn(model), context: model_context()}, %{})

        assert outcome.status == :error
        assert outcome.category == category
        assert outcome.retryable == retryable
        assert is_binary(outcome.reason)
        assert outcome.model == model
        assert next_turn.model_calls == 1
        assert next_turn.model_attempt == 1
        assert context.stage == :completed
        {model, outcome}
      end)

    assert outcomes["contract:string"].reason == "plain failure"
    assert outcomes["contract:tuple"].reason == "provider: down"
    assert outcomes["contract:unknown"].reason == "model request failed"
  end

  @tag obligation: ["jido.ai.model_execution.I1", "jido.ai.model_execution.I3"]
  test "provider cache and timeout options are derived only from the portable turn" do
    owner = self()

    stub(ReqLLM, :generate_text, fn model, context, options ->
      send(owner, {:model_options, model, options})
      {:ok, response(model, context)}
    end)

    cases = [
      {"openai:model", %{enabled: true, ttl: "5m"}, %{provider_options: [existing: true]}},
      {"openai:no-ttl", %{enabled: true}, %{}},
      {"anthropic:model", %{enabled: true, ttl: "1h"}, %{}},
      {"bedrock:model", %{enabled: true, ttl: "1m"}, %{}},
      {"amazon_bedrock:model", %{enabled: true}, %{}},
      {"other:model", %{enabled: true, ttl: "5m"}, %{}},
      {"disabled:model", %{enabled: false, ttl: "5m"}, %{telemetry: [custom: true]}}
    ]

    for {model, prompt_cache, options} <- cases do
      turn =
        turn(model,
          prompt_cache: prompt_cache,
          options: Map.merge(%{"total_timeout" => 50_000}, options),
          max_elapsed_ms: 10_000
        )

      assert {:ok, %{outcome: %{status: :ok}, context: %{stage: :completed}}} =
               CallModel.run(%{turn: turn, context: model_context()}, %{})

      assert_receive {:model_options, ^model, request_options}
      assert request_options[:total_timeout] in 1..10_000

      assert get_in(request_options, [:telemetry, :conversation_id]) ==
               "session:call-model:thread"

      provider_options = Map.new(request_options[:provider_options] || %{})

      case model do
        "openai:model" ->
          assert provider_options.existing
          assert provider_options.prompt_cache_key == "session:call-model"
          assert provider_options.prompt_cache_options == %{ttl: "5m"}

        "openai:no-ttl" ->
          assert provider_options.prompt_cache_key == "session:call-model"
          refute Map.has_key?(provider_options, :prompt_cache_options)

        "anthropic:model" ->
          assert provider_options.anthropic_prompt_cache
          assert provider_options.anthropic_prompt_cache_ttl == "1h"

        model when model in ["bedrock:model", "amazon_bedrock:model"] ->
          assert provider_options.prompt_cache

        _other ->
          assert provider_options == %{}
      end
    end
  end

  @tag obligation: "jido.ai.model_execution.I4"
  test "known portable options reach generation and streaming as keyword entries" do
    owner = self()

    for operation <- [:generate_text, :stream_text] do
      stub(ReqLLM, operation, fn _model, _context, options ->
        send(owner, {:options, options})
        {:error, :closed}
      end)
    end

    for stream <- [false, true] do
      turn = turn("contract:options", stream: stream, options: %{"temperature" => 0.2})
      assert {:ok, _result} = CallModel.run(%{turn: turn, context: model_context()}, %{})
      assert_receive {:options, options}
      assert Keyword.keyword?(options)
      assert options[:temperature] == 0.2
    end
  end

  @tag obligation: "jido.ai.model_execution.I4"
  test "only selected tools reach generation and streaming" do
    owner = self()

    for operation <- [:generate_text, :stream_text] do
      stub(ReqLLM, operation, fn _model, context, options ->
        send(owner, {:tools, context.tools, options})
        {:error, :closed}
      end)
    end

    cases = [
      {[], :optional, true, []},
      {[], :disabled, true, []},
      {[Jido.Test.AI.Tools.Add], :required, false, []},
      {[Jido.Test.AI.Tools.Add], :required, true, ["add"]}
    ]

    for stream <- [false, true], {tools, requirement, expose?, names} <- cases do
      turn =
        turn("contract:tools",
          stream: stream,
          options: %{tools: [%{name: "test_tool"}], tool_choice: :required, temperature: 0.2},
          tools: tools,
          tool_requirement: requirement
        )

      assert {:ok, _result} = CallModel.run(%{turn: turn, context: model_context(), tools: expose?}, %{})
      assert_receive {:tools, context_tools, options}
      assert Enum.map(context_tools, & &1.name) == names
      assert Keyword.get(options, :tools, []) == context_tools
      assert options[:temperature] == 0.2

      expected_choice =
        case {requirement, names} do
          {:disabled, _} -> :none
          {:required, [_ | _]} -> :required
          _ -> nil
        end

      assert options[:tool_choice] == expected_choice
    end
  end

  @tag obligation: "jido.ai.model_execution.I4"
  test "stream events reuse one Session decode across chunks" do
    model = "openai:gpt-4o-mini"
    trace_target = {Jido.Session, :decode!, 1}
    Code.ensure_loaded!(Jido.Session)
    assert :erlang.trace_pattern(trace_target, true, [:call_count]) == 1
    on_exit(fn -> :erlang.trace_pattern(trace_target, false, [:call_count]) end)

    for chunk_count <- [1, 32] do
      expect(ReqLLM, :stream_text, fn ^model, context, options ->
        assert options[:telemetry][:conversation_id] == "session:call-model:thread"
        stream = ReqLLM.Cache.stream_response(response(model, context), ReqLLM.model!(model), context)
        {:ok, %{stream | stream: List.duplicate(ReqLLM.StreamChunk.text("x"), chunk_count)}}
      end)

      source = Jido.Signal.new!("jido.ai.request", %{}, source: "urn:test:call-model")

      context = %{
        signal: source,
        agent_signal_source: source.source,
        jido_ai_dispatch: {:pid, target: self()}
      }

      {:call_count, before_count} = :erlang.trace_info(trace_target, :call_count)

      assert {:ok, %{outcome: %{status: :ok}}} =
               CallModel.run(%{turn: turn(model, stream: true), context: model_context()}, context)

      assert :erlang.trace_info(trace_target, :call_count) == {:call_count, before_count + 1}

      assert_receive {:signal, %{type: "jido.ai.model.stream.started", data: started}}
      stable_keys = [:stream_id, :session_id, :thread_id, :request_id, :run_id]
      assert started.sequence == 0

      for sequence <- 1..chunk_count do
        assert_receive {:signal, %{type: "jido.ai.model.stream.chunk", data: chunk}}
        assert chunk.sequence == sequence
        assert chunk.timestamp_ms >= started.timestamp_ms
        assert Map.take(chunk, stable_keys) == Map.take(started, stable_keys)
      end

      assert_receive {:signal, %{type: "jido.ai.model.stream.completed", data: completed}}
      assert completed.sequence == chunk_count + 1
      assert Map.take(completed, stable_keys) == Map.take(started, stable_keys)
    end
  end

  @tag obligation: "jido.ai.model_execution.I4"
  test "stream setup returns one normal error outcome when the provider cannot start" do
    expect(ReqLLM, :stream_text, fn _model, _context, _options -> {:error, :closed} end)

    assert {:ok, %{outcome: outcome, context: context}} =
             CallModel.run(
               %{turn: turn("contract:stream-start", stream: true), context: model_context()},
               %{}
             )

    assert outcome.status == :error
    assert outcome.retryable
    assert outcome.reason == "closed"
    assert context.stage == :completed
  end

  @tag obligation: ["jido.ai.model_execution.I1", "jido.ai.model_execution.I3"]
  test "structured objects do not hide actionable agent tool calls" do
    stub(ReqLLM, :generate_text, fn model, context, _options ->
      call = ReqLLM.ToolCall.new("call-1", "add", ~s({"left":1,"right":2}))

      {:ok,
       %ReqLLM.Response{
         id: "response-1",
         model: model,
         context: context,
         finish_reason: :tool_calls,
         message: ReqLLM.Context.assistant("", tool_calls: [call]),
         object: %{"summary" => "ready"},
         usage: %{input_tokens: 1, output_tokens: 1}
       }}
    end)

    turn =
      turn("contract:tool-call",
        tools: [Jido.Test.AI.Tools.Add],
        output_schema: %{
          "type" => "object",
          "properties" => %{"summary" => %{"type" => "string"}}
        }
      )

    assert {:ok, %{outcome: outcome}} =
             CallModel.run(%{turn: turn, context: model_context()}, %{})

    assert outcome.kind == :tool_calls
    assert [%{name: "add"}] = outcome.tool_calls
    assert outcome.output == %{"summary" => "ready"}
  end

  defp turn(model, overrides \\ []) do
    session = Jido.Session.new(id: "session:call-model", now: 1)

    %{
      models: [model],
      model_index: 0,
      model_calls: 0,
      model_attempt: 0,
      max_model_calls: 20,
      started_at_ms: System.system_time(:millisecond),
      max_elapsed_ms: nil,
      max_input_tokens: nil,
      max_output_tokens: nil,
      max_total_tokens: nil,
      max_total_cost: nil,
      options: %{},
      prompt_cache: %{enabled: false},
      session: Jido.Session.encode(session),
      request_id: "request-1",
      run_id: "run-1",
      stream: false,
      tools: [],
      tool_requirement: :optional,
      tool_rounds: 0,
      output_schema: nil,
      usage: Usage.zero()
    }
    |> Map.merge(Map.new(overrides))
  end

  defp model_context do
    {:ok, context} = Context.new(ReqLLM.Context.new([ReqLLM.Context.user("contract")]))
    context
  end

  defp response(model, context) do
    %ReqLLM.Response{
      id: "response-1",
      model: model,
      context: context,
      finish_reason: :stop,
      message: ReqLLM.Context.assistant("done"),
      usage: %{input_tokens: 1, output_tokens: 1}
    }
  end
end
