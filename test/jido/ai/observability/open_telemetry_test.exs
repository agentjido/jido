defmodule Jido.AI.Observability.OpenTelemetryTest do
  use Covenant.Case, component: "jido.ai.observability", async: false

  @moduletag obligation: [
               "jido.ai.observability.I1",
               "jido.ai.observability.I2",
               "jido.ai.observability.I3",
               "jido.ai.observability.I4",
               "jido.ai.observability.I5"
             ]

  import Mimic
  import Jido.Test.Eventually

  alias Jido.Telemetry.AI, as: Telemetry
  alias Jido.Telemetry.AI.{CorrelationStore, OpenTelemetry}
  alias Jido.Test.Telemetry.OpenTelemetryTracer, as: TestTracer

  defmodule TracedTool do
    use Jido.Action,
      id: "jido.ai/test/traced-tool",
      name: "traced_tool",
      description: "Runs one traced tool operation.",
      schema: Jido.Joi.object(%{value: Jido.Joi.integer()}),
      output_schema: Jido.Joi.object(%{value: Jido.Joi.integer()})

    @impl Jido.Action
    def run(%{value: value}, _context) do
      tracer = :opentelemetry.get_application_tracer(__MODULE__)
      span = :otel_tracer.start_span(tracer, "tool.child", %{kind: :internal})
      :otel_span.end_span(span)
      {:ok, %{value: value}}
    end
  end

  defmodule TracedAgent do
    use Jido.AI.Agent,
      name: "traced_agent",
      description: "Tests portable GenAI telemetry",
      id: "jido.ai/test/traced-agent",
      vsn: 7

    ai do
      reasoning Jido.AI.Reasoning.ReAct

      tools do
        action Jido.AI.Observability.OpenTelemetryTest.TracedTool
      end
    end
  end

  setup :set_mimic_global
  setup :verify_on_exit!

  setup do
    previous_tracer = :opentelemetry.get_tracer()
    previous_ai_config = Application.fetch_env(:jido, :ai_opentelemetry)
    previous_jido_config = Application.fetch_env(:jido, :opentelemetry)
    previous_context = :otel_ctx.attach(:otel_ctx.new())

    assert :opentelemetry.set_default_tracer({TestTracer, %{owner: self(), status: :code_and_message}})
    Application.delete_env(:jido, :ai_opentelemetry)
    Application.put_env(:jido, :opentelemetry, %{enabled: false})
    :telemetry.detach("jido-ai-open-telemetry")
    ReqLLM.OpenTelemetry.detach("jido-ai-req-llm-open-telemetry")
    :ok = Telemetry.attach_open_telemetry()

    on_exit(fn ->
      :telemetry.detach("jido-ai-open-telemetry")
      :telemetry.detach("jido-ai-req-llm-open-telemetry")
      :otel_ctx.detach(previous_context)
      :opentelemetry.set_default_tracer(previous_tracer)
      restore_config(:jido, :ai_opentelemetry, previous_ai_config)
      restore_config(:jido, :opentelemetry, previous_jido_config)
    end)

    :ok
  end

  test "public attach requires a running correlation child and leaves AI events available" do
    start = [:jido, :ai, :agent, :start]
    stop = [:jido, :ai, :agent, :stop]
    metadata = %{turn_id: "late-attach-turn", agent_name: "late_attach"}
    measurements = %{monotonic_time: System.monotonic_time()}

    handler_id = {__MODULE__, self()}
    assert :ok = :telemetry.attach(handler_id, start, &__MODULE__.observe_event/4, self())
    on_exit(fn -> :telemetry.detach(handler_id) end)

    assert :ok = Supervisor.terminate_child(Jido.Test.Host, Telemetry)

    try do
      refute Telemetry.open_telemetry?()
      assert {:error, :correlation_store_unavailable} = Telemetry.attach_open_telemetry()
      :telemetry.execute(start, measurements, metadata)
      assert_received {:observed_ai_event, ^start}
      refute_received {:otel_start, _, _, _, _}

      assert {:ok, _pid} = Supervisor.restart_child(Jido.Test.Host, Telemetry)
      :telemetry.detach("jido-ai-open-telemetry")
      refute Telemetry.open_telemetry?()
      assert :ok = Telemetry.attach_open_telemetry()
      assert Telemetry.open_telemetry?()

      :telemetry.execute(start, measurements, metadata)
      assert_received {:otel_start, span, _, "invoke_agent late_attach", _}
      ids = TestTracer.ids(span)
      refute_received {:otel_end, ^ids, _}

      :telemetry.execute(stop, measurements, metadata)
      assert_received {:otel_end, ^ids, _}
    after
      if is_nil(Process.whereis(CorrelationStore)) do
        {:ok, _pid} = Supervisor.restart_child(Jido.Test.Host, Telemetry)
      end
    end
  end

  @doc false
  def observe_event(event, _measurements, _metadata, owner), do: send(owner, {:observed_ai_event, event})

  test "standard GenAI spans keep stable identity, conversation context, and tool parentage" do
    {:ok, calls} = Agent.start_link(fn -> 0 end)

    expect(ReqLLM, :generate_text, 2, fn model, context, options ->
      record_model_probe(options)

      case Agent.get_and_update(calls, fn count -> {count + 1, count + 1} end) do
        1 ->
          tool_calls = [ReqLLM.ToolCall.new("tool-call-1", "traced_tool", ~s({"value":7}))]
          {:ok, tool_response(model, context, tool_calls, "tool-request")}

        2 ->
          {:ok, response(model, context, "Done.", "final")}
      end
    end)

    instance = String.to_atom("jido_ai_otel_#{System.unique_integer([:positive])}")
    start_supervised!({Jido, name: instance, namespace: Atom.to_string(instance)}, id: instance)

    assert {:ok, server} = Jido.start_agent(instance, TracedAgent, id: "runtime-agent-1")
    assert :ok = Jido.AgentServer.await_ready(server)

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} =
             Jido.AgentServer.call(server, TracedAgent.request_signal!(%{input: "Run the tool."}))

    events = receive_otel([])

    {agent_span, _agent_parent, agent_start} = find_start(events, "invoke_agent traced_agent")
    agent_ids = TestTracer.ids(agent_span)

    assert agent_start.attributes["gen_ai.operation.name"] == "invoke_agent"
    assert agent_start.attributes["gen_ai.agent.id"] == "jido.ai/test/traced-agent"
    assert agent_start.attributes["gen_ai.agent.name"] == "traced_agent"
    assert agent_start.attributes["gen_ai.agent.version"] == "7"

    assert agent_start.attributes["gen_ai.agent.description"] ==
             "Tests portable GenAI telemetry"

    assert agent_start.attributes["jido.ai.agent.instance.id"] == "runtime-agent-1"

    {tool_span, tool_parent, tool_start} = find_start(events, "execute_tool traced_tool")
    tool_ids = TestTracer.ids(tool_span)

    assert TestTracer.ids(tool_parent).span_id == agent_ids.span_id
    assert tool_start.attributes["gen_ai.operation.name"] == "execute_tool"
    assert tool_start.attributes["gen_ai.tool.call.id"] == "tool-call-1"
    assert tool_start.attributes["gen_ai.tool.name"] == "traced_tool"
    assert tool_start.attributes["gen_ai.tool.type"] == "function"

    assert tool_start.attributes["gen_ai.tool.description"] ==
             "Runs one traced tool operation."

    assert tool_start.attributes["gen_ai.conversation.id"] ==
             "session:runtime-agent-1:thread"

    assert tool_start.attributes["session.id"] == "session:runtime-agent-1"

    {_child_span, child_parent, _child_start} = find_start(events, "tool.child")
    assert TestTracer.ids(child_parent).span_id == tool_ids.span_id

    agent_finish = merged_attributes(events, agent_ids)
    assert agent_finish["gen_ai.conversation.id"] == "session:runtime-agent-1:thread"
    assert agent_finish["session.id"] == "session:runtime-agent-1"
    assert agent_finish["jido.ai.session.id"] == "session:runtime-agent-1"
    assert agent_finish["jido.ai.run.id"]

    model_starts = find_starts_with(events, "chat ")

    assert length(model_starts) == 2,
           "expected two model spans, got #{inspect(start_names(events))}"

    assert Enum.all?(model_starts, fn {_span, parent, opts} ->
             TestTracer.ids(parent).span_id == agent_ids.span_id and
               opts.attributes["gen_ai.conversation.id"] ==
                 "session:runtime-agent-1:thread"
           end)

    refute vendor_attribute?(agent_start.attributes)
    refute vendor_attribute?(tool_start.attributes)
  end

  test "failed owned spans emit error type, status message, and restore context" do
    before = :otel_tracer.current_span_ctx()
    attempt_id = "failed-tool-#{System.unique_integer([:positive])}"

    start_metadata = %{
      attempt_id: attempt_id,
      tool_name: "failed_tool",
      tool_call_id: "call-failed",
      turn_id: "turn-failed"
    }

    :telemetry.execute(
      [:jido, :ai, :tool, :start],
      %{monotonic_time: System.monotonic_time()},
      start_metadata
    )

    OpenTelemetry.with_tool_span(start_metadata, fn ->
      refute :otel_tracer.current_span_ctx() == before
    end)

    :telemetry.execute(
      [:jido, :ai, :tool, :stop],
      %{duration: 10},
      Map.merge(start_metadata, %{
        status: :error,
        error_type: :tool_execution_failed,
        retryable?: false
      })
    )

    assert :otel_tracer.current_span_ctx() == before

    events = receive_otel([])
    {span, _parent, _opts} = find_start(events, "execute_tool failed_tool")
    ids = TestTracer.ids(span)
    final = merged_attributes(events, ids)

    assert final["error.type"] == "tool_execution_failed"
    assert final["jido.ai.tool.retryable"] == false
    assert {:otel_status, ids, :error, "tool_execution_failed"} in events
  end

  test "expired span correlations close the span and the tool restores its context" do
    before = :otel_tracer.current_span_ctx()
    attempt_id = "expired-tool-#{System.unique_integer([:positive])}"

    metadata = %{attempt_id: attempt_id, tool_name: "expired_tool", turn_id: "turn-expired"}
    :telemetry.execute([:jido, :ai, :tool, :start], %{monotonic_time: System.monotonic_time()}, metadata)

    OpenTelemetry.with_tool_span(metadata, fn ->
      refute :otel_tracer.current_span_ctx() == before
      assert CorrelationStore.prune_stale(0) >= 1
    end)

    assert :otel_tracer.current_span_ctx() == before

    events = receive_otel([])
    {span, _parent, _opts} = find_start(events, "execute_tool expired_tool")
    ids = TestTracer.ids(span)
    final = merged_attributes(events, ids)

    assert final["error.type"] == "jido.ai.telemetry.correlation_expired"

    assert {:otel_status, ids, :error, "jido.ai.telemetry.correlation_expired"} in events
    assert Enum.any?(events, &match?({:otel_end, ^ids, _timestamp}, &1))
  end

  test "stopping AI telemetry ends the active tool span and the caller restores its context" do
    before = :otel_tracer.current_span_ctx()
    metadata = %{attempt_id: "shutdown-tool", tool_name: "shutdown_tool", turn_id: "turn-shutdown"}
    :telemetry.execute([:jido, :ai, :tool, :start], %{monotonic_time: System.monotonic_time()}, metadata)

    try do
      OpenTelemetry.with_tool_span(metadata, fn ->
        refute :otel_tracer.current_span_ctx() == before
        assert :ok = Supervisor.terminate_child(Jido.Test.Host, Telemetry)
      end)

      assert :otel_tracer.current_span_ctx() == before
      events = receive_otel([])
      {span, _parent, _opts} = find_start(events, "execute_tool shutdown_tool")
      ids = TestTracer.ids(span)
      assert [_once] = Enum.filter(events, &match?({:otel_end, ^ids, _timestamp}, &1))
    after
      {:ok, _pid} = Supervisor.restart_child(Jido.Test.Host, Telemetry)
    end
  end

  test "killing the correlation store closes its spans before it can restart" do
    metadata = %{turn_id: "killed-store-turn", agent_name: "killed_store"}
    start = [:jido, :ai, :agent, :start]
    :telemetry.execute(start, %{monotonic_time: System.monotonic_time()}, metadata)
    assert_received {:otel_start, span, _, "invoke_agent killed_store", _}
    ids = TestTracer.ids(span)
    original = Process.whereis(CorrelationStore)

    Process.exit(original, :kill)
    assert_receive {:otel_end, ^ids, _}, 2_000
    assert_eventually(Process.whereis(CorrelationStore) != original and Telemetry.open_telemetry?())
    refute_received {:otel_end, ^ids, _}
  end

  test "a failed ReqLLM bridge setup removes all partially attached handlers" do
    assert :ok = Supervisor.terminate_child(Jido.Test.Host, Telemetry)
    Application.put_env(:jido, :ai_opentelemetry, options: [req_llm: :invalid])

    try do
      assert {:error, _reason} = Supervisor.restart_child(Jido.Test.Host, Telemetry)

      ids = Enum.map(:telemetry.list_handlers([]), & &1.id)

      for id <- [
            "jido-ai-runtime-telemetry",
            "jido-ai-semantic-logger",
            "jido-ai-open-telemetry",
            "jido-ai-req-llm-open-telemetry"
          ] do
        refute id in ids
      end
    after
      Application.delete_env(:jido, :ai_opentelemetry)
      {:ok, _pid} = Supervisor.restart_child(Jido.Test.Host, Telemetry)
    end
  end

  defp receive_otel(events) do
    receive do
      {:otel_start, _span, _parent, _name, _opts} = event -> receive_otel([event | events])
      {:otel_set_attribute, _ids, _key, _value} = event -> receive_otel([event | events])
      {:otel_set_attributes, _ids, _attributes} = event -> receive_otel([event | events])
      {:otel_event, _ids, _name, _attributes} = event -> receive_otel([event | events])
      {:otel_events, _ids, _span_events} = event -> receive_otel([event | events])
      {:otel_status, _ids, _code, _description} = event -> receive_otel([event | events])
      {:otel_update_name, _ids, _name} = event -> receive_otel([event | events])
      {:otel_end, _ids, _timestamp} = event -> receive_otel([event | events])
    after
      20 -> Enum.reverse(events)
    end
  end

  defp find_start(events, name) do
    case find_starts(events, name) do
      [{span, parent, opts} | _rest] -> {span, parent, opts}
      [] -> flunk("missing OpenTelemetry span #{inspect(name)}")
    end
  end

  defp find_starts(events, name) do
    for {:otel_start, span, parent, ^name, opts} <- events, do: {span, parent, opts}
  end

  defp find_starts_with(events, prefix) do
    for {:otel_start, span, parent, name, opts} <- events,
        String.starts_with?(name, prefix),
        do: {span, parent, opts}
  end

  defp start_names(events) do
    for {:otel_start, _span, _parent, name, _opts} <- events, do: name
  end

  defp merged_attributes(events, ids) do
    Enum.reduce(events, %{}, fn
      {:otel_set_attributes, event_ids, attributes}, merged when event_ids == ids ->
        Map.merge(merged, attributes)

      _event, merged ->
        merged
    end)
  end

  defp vendor_attribute?(attributes) do
    Enum.any?(Map.keys(attributes), fn key ->
      String.starts_with?(key, "langfuse.") or String.starts_with?(key, "dd.")
    end)
  end

  defp record_model_probe(options) do
    conversation_id = get_in(options, [:telemetry, :conversation_id])
    tracer = :opentelemetry.get_application_tracer(__MODULE__)

    span =
      :otel_tracer.start_span(tracer, "chat mock", %{
        kind: :client,
        attributes: %{
          "gen_ai.operation.name" => "chat",
          "gen_ai.request.model" => "mock",
          "gen_ai.conversation.id" => conversation_id
        }
      })

    :otel_span.end_span(span)
  end

  defp restore_config(application, key, {:ok, config}),
    do: Application.put_env(application, key, config)

  defp restore_config(application, key, :error),
    do: Application.delete_env(application, key)

  defp response(model, context, text, id) do
    %ReqLLM.Response{
      id: id,
      model: model,
      context: context,
      finish_reason: :stop,
      message: ReqLLM.Context.assistant(text)
    }
  end

  defp tool_response(model, context, calls, id) do
    %ReqLLM.Response{
      id: id,
      model: model,
      context: context,
      finish_reason: :tool_calls,
      message: ReqLLM.Context.assistant("", tool_calls: calls)
    }
  end
end
