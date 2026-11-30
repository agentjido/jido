defmodule Jido.Telemetry.OpenTelemetryTest do
  use Covenant.Case, component: "jido.telemetry.open_telemetry", async: false

  @moduletag obligation: ["jido.telemetry.open_telemetry.I1", "jido.telemetry.open_telemetry.I2"]

  alias Jido.AgentServer
  alias Jido.Persistence.Store
  alias Jido.Signal
  alias Jido.Signal.Context, as: SignalContext
  alias Jido.Telemetry.OpenTelemetry
  alias Jido.Telemetry.Semantic
  alias Jido.Trace
  alias Jido.Trace.Context
  alias Jido.Test.Telemetry.OpenTelemetryTracer, as: TestTracer

  defmodule NotifyFacet do
    @behaviour Jido.Plugin
    def after_commit(_runtime, _commit, _opts), do: :ok
  end

  defmodule NotifyPlugin do
    use Jido.Plugin

    @impl true
    defdelegate after_commit(runtime, commit, opts),
      to: Jido.Telemetry.OpenTelemetryTest.NotifyFacet
  end

  defmodule Add do
    use Jido.Action,
      name: "traced_notification_add",
      schema: Zoi.object(%{amount: Zoi.integer()}, unrecognized_keys: :preserve)

    def run(%{amount: amount}, context),
      do: {:ok, %{context.agent_state | count: context.agent_state.count + amount}}
  end

  defmodule NotifyAgent do
    use Jido.Agent, name: "traced_notification_agent", plugins: [NotifyPlugin]

    state do
      schema Zoi.object(%{count: Zoi.integer() |> Zoi.default(0)}, unrecognized_keys: :preserve)
    end

    routes do
      route "trace.add", Add
    end
  end

  defmodule ScanAdapter do
    def scan("scan/", nil, _limit, _opts), do: {:ok, [{"scan/key", "bytes"}], "next"}
    def scan("scan/", "next", _limit, _opts), do: {:error, :not_found}
  end

  setup do
    previous_tracer = :opentelemetry.get_tracer()
    previous_config = Application.fetch_env(:jido, :opentelemetry)
    previous_context = :otel_ctx.attach(:otel_ctx.new())

    assert :opentelemetry.set_default_tracer({TestTracer, self()})
    Application.delete_env(:jido, :opentelemetry)
    Context.clear()

    on_exit(fn ->
      Context.clear()
      :otel_ctx.detach(previous_context)
      :opentelemetry.set_default_tracer(previous_tracer)

      case previous_config do
        {:ok, config} -> Application.put_env(:jido, :opentelemetry, config)
        :error -> Application.delete_env(:jido, :opentelemetry)
      end
    end)

    :ok
  end

  test "the bridge normalizes scalar attributes and drops unsupported values" do
    span =
      OpenTelemetry.start(
        [:jido, :topology, :operation],
        %{
          "external" => "ignored",
          topology_operation: :repair,
          schema_version: 1,
          trace_id: "trace",
          span_id: "span",
          parent_span_id: "parent",
          error_code: :conflict,
          ready?: true,
          absent: nil,
          nested: %{private: true},
          fractional: 0.5
        },
        %{count: 2, duration: 3, monotonic_time: 4, system_time: 5}
      )

    assert_receive {:otel_start, _ctx, _parent, "jido.topology.repair", opts}

    assert opts.attributes == %{
             "jido.topology.operation" => "repair",
             "jido.schema.version" => 1,
             "jido.trace.id" => "trace",
             "jido.span.id" => "span",
             "jido.parent_span.id" => "parent",
             "jido.error.code" => "conflict",
             "jido.ready" => true,
             "jido.count" => 2
           }

    assert :ok =
             OpenTelemetry.finish(span, :stop, %{status: :error, error_type: "storage"}, %{}, 99)

    ids = TestTracer.ids(span.span_ctx)
    assert_receive {:otel_set_attributes, ^ids, %{"error.type" => "storage"}}
    assert_receive {:otel_status, ^ids, :error}
    assert_receive {:otel_end, ^ids, 99}
  end

  test "direct bridge spans accept explicit parents and links" do
    parent = OpenTelemetry.start([:jido, :parent], %{}, %{})
    assert_receive {:otel_start, parent_ctx, _, "jido.parent", _}
    parent_ids = TestTracer.ids(parent_ctx)
    assert :ok = OpenTelemetry.finish(parent, :stop, %{}, %{}, 10)

    child = OpenTelemetry.start([:jido, :child], %{}, %{}, parent_span: parent)
    assert_receive {:otel_start, _, actual_parent, "jido.child", _}
    assert TestTracer.ids(actual_parent) == parent_ids
    assert :ok = OpenTelemetry.finish(child, :stop, %{}, %{}, 11)

    assert :ok =
             OpenTelemetry.point([:jido, :point], %{}, %{},
               parent_span: parent,
               link_span: parent
             )

    assert_receive {:otel_start, point, actual_parent, "jido.point", opts}
    assert TestTracer.ids(actual_parent) == parent_ids
    assert [%{trace_id: trace_id, span_id: span_id}] = opts.links
    assert %{trace_id: trace_id, span_id: span_id} == Map.take(parent_ids, [:trace_id, :span_id])
    ids = TestTracer.ids(point)
    assert_receive {:otel_end, ^ids, timestamp}
    assert timestamp == opts.start_time
    refute :otel_span.is_valid(:otel_tracer.current_span_ctx())

    assert :ok =
             OpenTelemetry.point(
               [:jido, :failed_point],
               %{status: :error, error_type: :timeout},
               %{count: 2}
             )

    assert_receive {:otel_start, failed_point, _parent, "jido.failed_point", failed_opts}
    assert failed_opts.attributes["jido.status"] == "error"
    assert failed_opts.attributes["jido.count"] == 2
    assert failed_opts.attributes["error.type"] == "timeout"
    failed_ids = TestTracer.ids(failed_point)
    assert_receive {:otel_status, ^failed_ids, :error}
    assert_receive {:otel_end, ^failed_ids, _timestamp}
  end

  test "missing carriers do not install context and callback faults restore the caller context" do
    before = OpenTelemetry.current_context()

    for carrier <- [nil, :invalid, %{}, %{traceparent: 123, tracestate: [:invalid]}] do
      assert OpenTelemetry.context_from_trace(carrier) == nil
      assert OpenTelemetry.restore_trace_context(carrier) == nil
    end

    assert OpenTelemetry.with_context(nil, fn -> :returned end) == :returned
    assert OpenTelemetry.detach_trace_context(nil) == :ok
    incoming = Trace.new(trace_flags: "01")

    context_without_state = OpenTelemetry.context_from_trace(incoming)

    OpenTelemetry.with_context(context_without_state, fn ->
      assert :otel_span.hex_trace_id(:otel_tracer.current_span_ctx()) == incoming.trace_id
    end)

    context = OpenTelemetry.context_from_trace(incoming)

    assert_raise RuntimeError, "work failed", fn ->
      OpenTelemetry.with_context(context, fn ->
        assert :otel_span.hex_trace_id(:otel_tracer.current_span_ctx()) == incoming.trace_id
        raise "work failed"
      end)
    end

    assert OpenTelemetry.current_context() == before

    restore = OpenTelemetry.restore_trace_context(incoming)

    refute is_nil(restore)
    assert OpenTelemetry.detach_trace_context(restore) == :ok
  end

  test "configuration maps disable tracing and malformed configuration fails closed" do
    Application.put_env(:jido, :opentelemetry, %{enabled: false})
    refute OpenTelemetry.enabled?()
    assert OpenTelemetry.start([:jido, :disabled], %{}, %{}) == nil
    assert OpenTelemetry.current_context() == nil
    assert OpenTelemetry.point([:jido, :disabled], %{}, %{}) == :ok
    assert OpenTelemetry.finish(nil, :stop, %{}, %{}, 0) == :ok

    Application.put_env(:jido, :opentelemetry, :default)
    assert OpenTelemetry.enabled?()
    Application.put_env(:jido, :opentelemetry, [:invalid | :tail])
    refute OpenTelemetry.enabled?()
  end

  test "bad event names do not interrupt the caller or alter its context" do
    before = OpenTelemetry.current_context()
    assert OpenTelemetry.start(["not-an-atom"], %{}, %{}) == nil
    assert OpenTelemetry.point(["not-an-atom"], %{}, %{}) == :ok
    assert OpenTelemetry.current_context() == before
  end

  test "malformed semantic bridge options retain exact event times" do
    prefix = [:jido, :malformed_options]
    point_event = prefix ++ [:point]
    handler = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(
        handler,
        point_event,
        fn _event, measurements, _metadata, owner ->
          send(owner, {:semantic_point, measurements})
        end,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    span = Semantic.start(prefix, %{}, %{}, :invalid)
    assert_receive {:otel_start, _otel_span, _parent, "jido.malformed_options", start_opts}
    assert start_opts.start_time == span.at
    assert :ok = Semantic.finish(span, %{status: :ok})
    span_ids = TestTracer.ids(span.otel.span_ctx)
    assert_receive {:otel_end, ^span_ids, _ended_at}

    assert :ok = Semantic.point(point_event, %{}, %{}, :invalid)

    assert_receive {:otel_start, point_span, _parent, "jido.malformed_options.point", point_opts}
    assert_receive {:otel_end, point_ids, point_end}
    assert point_ids == TestTracer.ids(point_span)
    assert point_end == point_opts.start_time

    assert_receive {:semantic_point, %{monotonic_time: event_time}}
    assert point_opts.start_time == event_time
  end

  test "exception event and status failures still end spans and restore context" do
    for callback <- [:add_event, :set_status] do
      assert :opentelemetry.set_default_tracer({TestTracer, %{owner: self(), fail: callback}})
      before = OpenTelemetry.current_context()
      span = OpenTelemetry.start([:jido, :fault], %{}, %{})
      ids = TestTracer.ids(span.span_ctx)
      assert :ok = OpenTelemetry.finish(span, :exception, %{status: :error}, %{}, 12)
      assert_receive {:otel_end, ^ids, 12}
      assert OpenTelemetry.current_context() == before
    end
  end

  test "an end-span failure restores the caller context" do
    assert :opentelemetry.set_default_tracer({TestTracer, %{owner: self(), fail: :end_span}})
    before = OpenTelemetry.current_context()
    span = OpenTelemetry.start([:jido, :fault], %{}, %{})
    assert :otel_span.is_valid(span.span_ctx)
    refute OpenTelemetry.current_context() == before

    assert :ok = OpenTelemetry.finish(span, :stop, %{status: :ok}, %{}, 12)
    assert OpenTelemetry.current_context() == before
  end

  test "semantic spans use bounded names and attributes" do
    assert Jido.Telemetry.open_telemetry?()

    span =
      Semantic.start(
        [:jido, :agent, :turn],
        %{agent_id: "agent-1", stage: :evaluate, private: "secret"},
        %{state_version: 3, private_count: 99}
      )

    assert_receive {:otel_start, otel_span, parent, "jido.agent.turn", start_opts}
    refute :otel_span.is_valid(parent)
    assert TestTracer.ids(otel_span) == TestTracer.ids(span.otel.span_ctx)
    assert start_opts.kind == :internal
    assert start_opts.start_time == span.at
    assert start_opts.attributes["jido.agent.id"] == "agent-1"
    assert start_opts.attributes["jido.stage"] == "evaluate"
    assert start_opts.attributes["jido.state.version"] == 3
    refute Map.has_key?(start_opts.attributes, "jido.private")
    refute Map.has_key?(start_opts.attributes, "jido.private.count")

    assert :ok =
             Semantic.finish(span, %{status: :ok, stage: :commit}, %{state_version_after: 4})

    span_ids = TestTracer.ids(otel_span)
    assert_receive {:otel_set_attributes, ^span_ids, final_attributes}
    assert final_attributes["jido.status"] == "ok"
    assert final_attributes["jido.stage"] == "commit"
    assert final_attributes["jido.state.version.after"] == 4
    refute Map.has_key?(final_attributes, "error.type")
    assert_receive {:otel_end, ^span_ids, ended_at} when is_integer(ended_at)
    assert ended_at >= span.at
    refute_received {:otel_status, ^span_ids, _status}

    assert :ok = Semantic.finish(span, %{status: :error})
    refute_received {:otel_end, ^span_ids, _timestamp}
  end

  test "a direct bridge span ends once" do
    span = OpenTelemetry.start([:jido, :once], %{}, %{}, start_time: 10)
    assert_receive {:otel_start, otel_span, _parent, "jido.once", %{start_time: 10}}
    ids = TestTracer.ids(otel_span)

    assert :ok = OpenTelemetry.finish(span, :stop, %{status: :ok}, %{}, 20)
    assert_receive {:otel_end, ^ids, 20}
    assert :ok = OpenTelemetry.finish(span, :exception, %{status: :error}, %{}, 30)
    refute_receive {:otel_end, ^ids, 30}
  end

  test "cancelled spans do not set OpenTelemetry error status" do
    span = OpenTelemetry.start([:jido, :cancelled], %{}, %{})
    assert_receive {:otel_start, otel_span, _parent, "jido.cancelled", _opts}
    ids = TestTracer.ids(otel_span)

    assert :ok = OpenTelemetry.finish(span, :stop, %{status: :cancelled}, %{}, 20)
    assert_receive {:otel_end, ^ids, 20}
    refute_received {:otel_status, ^ids, :error}
  end

  test "exceptions set error status without recording raw exception data" do
    span = Semantic.start([:jido, :agent, :directive], %{directive_module: __MODULE__})
    assert_receive {:otel_start, otel_span, _parent, "jido.agent.directive", _opts}
    span_ids = TestTracer.ids(otel_span)

    assert :ok =
             Semantic.finish(
               span,
               %{status: :error, error_type: :internal, kind: :error, private: "secret"},
               %{},
               :exception
             )

    assert_receive {:otel_set_attributes, ^span_ids, attributes}
    assert attributes["error.type"] == "internal"
    assert attributes["jido.error.type"] == "internal"
    refute attributes |> inspect() |> String.contains?("secret")

    assert_receive {:otel_event, ^span_ids, "exception", event_attributes}
    assert event_attributes["exception.type"] == "internal"
    assert event_attributes["jido.error.kind"] == "error"
    refute Map.has_key?(event_attributes, "exception.message")
    refute Map.has_key?(event_attributes, "exception.stacktrace")
    assert_receive {:otel_status, ^span_ids, :error}
    assert_receive {:otel_end, ^span_ids, _timestamp}
  end

  test "operation names are bounded by the semantic vocabulary" do
    lifecycle = Semantic.start([:jido, :agent, :lifecycle], %{operation: :activate})
    assert_receive {:otel_start, _span, _parent, "jido.agent.lifecycle.activate", _opts}
    Semantic.finish(lifecycle, %{status: :ok})
    assert_receive {:otel_end, _ids, _timestamp}

    persistence = Semantic.start([:jido, :persistence, :operation], %{operation: :load})
    assert_receive {:otel_start, _span, _parent, "jido.persistence.load", _opts}
    Semantic.finish(persistence, %{status: :ok})
    assert_receive {:otel_end, _ids, _timestamp}

    lifecycle_without_operation = Semantic.start([:jido, :agent, :lifecycle], %{})
    assert_receive {:otel_start, _span, _parent, "jido.agent.lifecycle", _opts}
    Semantic.finish(lifecycle_without_operation, %{status: :ok})
    assert_receive {:otel_end, _ids, _timestamp}

    persistence_without_operation = Semantic.start([:jido, :persistence, :operation], %{})
    assert_receive {:otel_start, _span, _parent, "jido.persistence.operation", _opts}
    Semantic.finish(persistence_without_operation, %{status: :ok})
    assert_receive {:otel_end, _ids, _timestamp}
  end

  test "invalid error fields cannot become OpenTelemetry attributes or status" do
    span = OpenTelemetry.start([:jido, :invalid_error], %{}, %{})
    assert_receive {:otel_start, otel_span, _parent, "jido.invalid_error", _opts}
    ids = TestTracer.ids(otel_span)

    assert :ok =
             OpenTelemetry.finish(
               span,
               :exception,
               %{status: :error, error_type: %{private: true}, kind: "error"},
               %{},
               12
             )

    assert_receive {:otel_set_attributes, ^ids, %{}}
    assert_receive {:otel_event, ^ids, "exception", %{}}
    refute_received {:otel_status, ^ids, :error}
    assert_receive {:otel_end, ^ids, 12}
  end

  test "settlement is a zero-duration span linked to its completed Turn" do
    turn = Semantic.start([:jido, :agent, :turn], %{turn_id: "turn-1"})
    assert_receive {:otel_start, turn_span, _parent, "jido.agent.turn", _opts}
    turn_ids = TestTracer.ids(turn_span)
    Semantic.finish(turn, %{status: :ok, stage: :commit})
    assert_receive {:otel_end, ^turn_ids, _timestamp}

    assert :ok =
             Semantic.point(
               [:jido, :agent, :turn, :settled],
               %{turn_id: "turn-1", status: :ok, stage: :directive},
               %{directive_completed: 1},
               link_span: turn
             )

    assert_receive {:otel_start, point_span, _parent, "jido.agent.turn.settled", opts}
    assert [%{trace_id: trace_id, span_id: span_id}] = opts.links
    assert trace_id == turn_ids.trace_id
    assert span_id == turn_ids.span_id

    point_ids = TestTracer.ids(point_span)
    assert_receive {:otel_end, ^point_ids, point_end}
    assert point_end == opts.start_time
  end

  test "settlement and effects spans share the completed Turn as parent" do
    start_supervised!({Jido, name: __MODULE__})
    assert {:ok, server} = Jido.start_agent(__MODULE__, NotifyAgent, id: "trace-review-agent")
    assert :ok = AgentServer.await_ready(server)

    signal = Signal.new!("trace.add", %{amount: 1}, source: "/test")
    incoming = Trace.new(trace_flags: "01")
    assert {:ok, traced} = SignalContext.put_trace(signal, incoming)

    for {signal, incoming} <- [{signal, nil}, {traced, incoming}] do
      assert {:ok, %AgentServer.TurnResult{status: :committed}} = AgentServer.call(server, signal)
      assert_receive {:otel_start, turn, parent, "jido.agent_server.turn", _opts}
      turn_ids = TestTracer.ids(turn)

      if incoming do
        assert :otel_span.hex_span_id(parent) == incoming.span_id
        assert :otel_span.hex_trace_id(turn) == incoming.trace_id
      else
        refute :otel_span.is_valid(parent)
      end

      assert_receive {:otel_start, _commit, commit_parent, "jido.agent_server.commit", _opts}
      assert TestTracer.ids(commit_parent) == turn_ids
      assert_receive {:otel_end, ^turn_ids, _at}

      for event <- ["turn.settled", "effects.start", "effects.stop"] do
        span_name = "jido.agent_server." <> event
        assert_receive {:otel_start, point, parent, ^span_name, %{start_time: at}}
        assert :otel_span.is_valid(parent)
        assert TestTracer.ids(parent) == turn_ids
        assert %{trace_id: trace_id} = point_ids = TestTracer.ids(point)
        assert trace_id == turn_ids.trace_id
        assert_receive {:otel_end, ^point_ids, ^at}
      end

      refute_received {:otel_end, ^turn_ids, _at}
    end
  end

  test "store scan events and spans identify the operation without scan data" do
    event_prefix = [:jido, :persistence, :store]
    handler = {__MODULE__, make_ref()}
    events = for ending <- [:start, :stop], do: event_prefix ++ [ending]

    :ok =
      :telemetry.attach_many(
        handler,
        events,
        fn event, measurements, metadata, owner -> send(owner, {event, measurements, metadata}) end,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    for {cursor, result, status} <- [
          {nil, {:ok, [{"scan/key", "bytes"}], "next"}, :ok},
          {"next", {:error, :not_found}, :not_found}
        ] do
      assert Store.scan({ScanAdapter, []}, "scan/", cursor: cursor) == result
      assert_receive {[:jido, :persistence, :store, :start], _, %{operation: :scan} = start}
      assert_receive {[:jido, :persistence, :store, :stop], %{duration: _}, %{operation: :scan} = stop}

      expected = %{schema_version: 1, adapter_module: ScanAdapter, operation: :scan}
      assert Map.drop(start, [:trace_id, :span_id]) == expected
      assert Map.drop(stop, [:trace_id, :span_id]) == Map.put(expected, :status, status)

      assert_receive {:otel_start, span, _parent, "jido.persistence.store", %{attributes: attributes}}

      assert attributes == %{
               "jido.adapter.module" => Atom.to_string(ScanAdapter),
               "jido.operation" => "scan",
               "jido.schema.version" => 1
             }

      ids = TestTracer.ids(span)
      assert_receive {:otel_end, ^ids, _ended_at}
    end
  end

  test "a struct result measurement preserves the return and restores the caller context" do
    prefix = [:jido, :struct_measurement]
    stop = prefix ++ [:stop]
    exception = prefix ++ [:exception]
    handler = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach_many(
        handler,
        [stop, exception],
        fn event, measurements, metadata, owner -> send(owner, {event, measurements, metadata}) end,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler) end)
    before = OpenTelemetry.current_context()
    result = {:ok, :work_finished}

    assert ^result =
             Semantic.with_span(prefix, %{}, %{}, fn -> result end, fn ^result -> %URI{} end)

    assert_receive {:otel_start, span, _parent, "jido.struct_measurement", _opts}
    ids = TestTracer.ids(span)
    assert_receive {^stop, %{duration: _duration}, %{status: :ok}}
    assert_receive {:otel_end, ^ids, _timestamp}
    assert OpenTelemetry.current_context() == before
    refute_received {:otel_end, ^ids, _timestamp}
    refute_received {^exception, _, _}
  end

  test "W3C context crosses Signal and task boundaries" do
    incoming = Trace.new(trace_flags: "01", tracestate: "vendor=value")
    source = Signal.new!("test.trace.source", %{}, source: "/test")
    assert {:ok, source} = SignalContext.put_trace(source, incoming)
    trace = Context.begin_turn(source)

    outer =
      Semantic.start(
        [:jido, :agent, :turn],
        trace |> Trace.metadata() |> Map.put(:turn_id, "turn-1")
      )

    assert_receive {:otel_start, outer_span, remote_parent, "jido.agent.turn", _opts}
    outer_ids = TestTracer.ids(outer_span)
    assert :otel_span.hex_trace_id(remote_parent) == incoming.trace_id
    assert :otel_span.hex_span_id(remote_parent) == incoming.span_id
    assert outer.trace.trace_id == outer_ids.hex_trace_id
    assert outer.trace.span_id == outer_ids.hex_span_id
    assert outer.trace.parent_span_id == incoming.span_id
    assert outer.trace.tracestate == "vendor=value"
    Context.put(outer.trace)

    captured = Context.capture()

    task =
      Task.async(fn ->
        Context.with_context(captured, fn ->
          child = Semantic.start([:jido, :agent, :directive], %{directive_module: __MODULE__})
          Semantic.finish(child, %{status: :ok})
        end)
      end)

    assert :ok = Task.await(task)
    assert_receive {:otel_start, child_span, child_parent, "jido.agent.directive", _opts}
    assert TestTracer.ids(child_parent) == outer_ids
    child_ids = TestTracer.ids(child_span)
    assert_receive {:otel_end, ^child_ids, _timestamp}

    target = Signal.new!("test.trace.target", %{}, source: "/test")
    assert {:ok, traced_target} = Context.propagate_to(target, source.id)
    propagated = SignalContext.get_trace(traced_target)
    assert propagated.trace_id == outer_ids.hex_trace_id
    assert propagated.span_id == outer_ids.hex_span_id
    assert propagated.trace_flags == "01"

    Semantic.finish(outer, %{status: :ok, stage: :commit})
    assert_receive {:otel_end, ^outer_ids, _timestamp}
    Context.clear()
    refute :otel_span.is_valid(:otel_tracer.current_span_ctx())
  end

  test "OpenTelemetry carrier conversion retains validated tracestate" do
    incoming = Trace.new(trace_flags: "01", tracestate: "vendor=value")
    context = OpenTelemetry.context_from_trace(incoming)

    trace =
      OpenTelemetry.with_context(context, fn ->
        span = OpenTelemetry.start([:jido, :carrier], %{}, %{})
        assert_receive {:otel_start, _span, parent, "jido.carrier", _opts}
        assert :otel_span.hex_trace_id(parent) == incoming.trace_id
        mapped = OpenTelemetry.trace_context(span)
        OpenTelemetry.finish(span, :stop, %{}, %{}, 10)
        mapped
      end)

    assert trace.trace_id == incoming.trace_id
    assert trace.trace_flags == "01"
    assert trace.tracestate == "vendor=value"
  end

  test "a new Turn removes the previous Turn parent context" do
    incoming = Trace.new()
    traced = Signal.new!("test.trace.first", %{}, source: "/test")
    assert {:ok, traced} = SignalContext.put_trace(traced, incoming)

    Context.begin_turn(traced)
    assert :otel_span.is_valid(:otel_tracer.current_span_ctx())

    untraced = Signal.new!("test.trace.second", %{}, source: "/test")
    Context.begin_turn(untraced)
    refute :otel_span.is_valid(:otel_tracer.current_span_ctx())
  end

  test "finishing a foreign span does not replace the task context" do
    foreign = OpenTelemetry.start([:jido, :foreign], %{}, %{})
    assert_receive {:otel_start, foreign_span, _parent, "jido.foreign", _opts}
    foreign_ids = TestTracer.ids(foreign_span)

    incoming = Trace.new()
    task_context = OpenTelemetry.context_from_trace(incoming)

    task =
      Task.async(fn ->
        OpenTelemetry.with_context(task_context, fn ->
          before = OpenTelemetry.current_context()
          assert :ok = OpenTelemetry.finish(foreign, :stop, %{}, %{}, 10)
          assert OpenTelemetry.current_context() == before
          :ok
        end)
      end)

    assert :ok = Task.await(task)
    assert_receive {:otel_end, ^foreign_ids, 10}
    :otel_ctx.detach(foreign.restore_context)
  end

  test "an untraced Signal lets the SDK make the root sampling decision" do
    source = Signal.new!("test.trace.source", %{}, source: "/test")
    trace = Context.begin_turn(source)
    span = Semantic.start([:jido, :agent, :turn], Trace.metadata(trace))

    assert_receive {:otel_start, otel_span, parent, "jido.agent.turn", _opts}
    refute :otel_span.is_valid(parent)
    assert span.trace.trace_id == TestTracer.ids(otel_span).hex_trace_id
    assert span.trace.trace_flags == "01"

    Semantic.finish(span, %{status: :ok})
  end

  test "configuration can disable OpenTelemetry without disabling semantic events" do
    Application.put_env(:jido, :opentelemetry, enabled: false)
    refute OpenTelemetry.enabled?()
    event = [:jido, :agent, :turn, :stop]
    handler = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(
        handler,
        event,
        fn event, measurements, metadata, owner ->
          send(owner, {:semantic_event, event, measurements, metadata})
        end,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    span = Semantic.start([:jido, :agent, :turn], %{turn_id: "turn-1"})
    assert span.otel == nil
    assert :ok = Semantic.finish(span, %{status: :ok, stage: :commit})
    assert_receive {:semantic_event, ^event, %{duration: duration}, %{status: :ok}}
    assert is_integer(duration)
    refute_received {:otel_start, _span, _parent, _name, _opts}
  end

  test "the API no-op tracer leaves semantic spans active" do
    assert :opentelemetry.set_default_tracer({:otel_tracer_noop, []})
    refute OpenTelemetry.enabled?()

    span = Semantic.start([:jido, :agent, :turn], %{turn_id: "turn-1"})

    assert span.otel == nil
    assert :ok = Semantic.finish(span, %{status: :ok, stage: :commit})

    assert :opentelemetry.set_default_tracer(:otel_tracer_noop)
    refute OpenTelemetry.enabled?()
  end

  test "a tracer callback failure does not stop semantic emission or leak context" do
    tracer = {TestTracer, %{owner: self(), fail: :set_attributes}}
    assert :opentelemetry.set_default_tracer(tracer)
    event = [:jido, :agent, :turn, :stop]
    handler = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(
        handler,
        event,
        fn event, measurements, metadata, owner ->
          send(owner, {:semantic_event, event, measurements, metadata})
        end,
        self()
      )

    on_exit(fn -> :telemetry.detach(handler) end)

    span = Semantic.start([:jido, :agent, :turn], %{turn_id: "turn-1"})
    assert_receive {:otel_start, _otel_span, _parent, "jido.agent.turn", _opts}
    assert :ok = Semantic.finish(span, %{status: :ok, stage: :commit})
    assert_receive {:semantic_event, ^event, %{duration: _duration}, %{status: :ok}}
    refute :otel_span.is_valid(:otel_tracer.current_span_ctx())
  end
end
