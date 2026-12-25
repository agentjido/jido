Code.require_file("continuation.ex", __DIR__)

defmodule Jido.Examples.BoundedContinuationTest do
  use Jido.Test.Case, async: false
  import Mimic

  alias Jido.AI.Thread.Projection
  alias Jido.Examples.BoundedContinuation, as: App
  alias Jido.Test.Examples.AIModel
  alias Jido.{Session, Thread}

  @moduletag :integration
  @moduletag :example
  @title "# 24_11 Bounded Continuation"

  setup :set_mimic_global
  setup :verify_on_exit!

  setup do
    %{services: %{stop: :atomics.new(1, []), read_observer: {:pid, target: self()}}}
  end

  test "two calls stop at the limit and one approved exchange reaches the next Turn", %{services: services} do
    app = App.new(unique_id("limit"), 4)
    session = with_failed_request(app.session)
    script_limit()
    assert {:ok, stopped, ""} = App.start(%{app | session: session}, services)

    assert [%{status: :blocked, reason_code: :limits, reason: "maximum model calls reached", model_calls: 2} = audit] =
             stopped.audit

    assert audit.usage.input_tokens == 10
    assert audit.usage.output_tokens == 4
    assert stopped.remaining == 2
    assert {:ok, []} = Projection.messages(stopped.session)
    assert_outcome(stopped, audit)
    assert_received {:signal, %{type: "example.guide.read", data: %{id: "guide"}}}

    assert {:stop, :invalid_grant, ^stopped} = App.continue(stopped, {:approve, "another", "guide"}, services)
    assert {:stop, :invalid_grant, ^stopped} = App.continue(stopped, {:approve, audit.run_id, "private"}, services)
    expect_summary()
    grant = {:approve, audit.run_id, "guide"}
    assert {:ok, finished, "Summary"} = App.continue(stopped, grant, services)
    assert finished.phase == :done
    assert finished.remaining == 1
    assert [next, ^audit] = finished.audit
    assert next.session_id == audit.session_id
    assert next.run_id != audit.run_id
    assert next.status == :completed
    assert {:ok, [%{role: :user}, %{role: :assistant}]} = Projection.messages(finished.session)
    assert {:stop, :done, ^finished} = App.continue(finished, grant, services)
    refute_received {:signal, %{type: "example.guide.read"}}
  end

  test "an operator stops the reply after a read and later authorizes a new Turn", %{services: services} do
    operator = self()

    expect(ReqLLM, :generate_text, 2, fn model, context, _ ->
      if List.last(context.messages).role == :user do
        read(model, context, "guide", "README.md")
      else
        assert List.last(context.messages).metadata.tool_output == %{"title" => @title}
        send(operator, {:answer_pending, self()})
        assert_receive :finish, 5_000
        {:ok, AIModel.text_response(model, context, "blocked text")}
      end
    end)

    request = Task.async(fn -> App.start(App.new(unique_id("operator"), 4), services, 3) end)
    assert_receive {:signal, %{type: "example.guide.read", data: %{id: "guide"}}}, 5_000
    assert_receive {:answer_pending, model}, 5_000
    :atomics.put(services.stop, 1, 1)
    send(model, :finish)
    assert {:ok, stopped, ""} = Task.await(request)

    assert [%{status: :blocked, reason_code: :output, reason: "Operator stopped the request.", model_calls: 2} = audit] =
             stopped.audit

    assert_outcome(stopped, audit)
    assert {:ok, []} = Projection.messages(stopped.session)
    assert {:stop, :operator_stop, ^stopped} = App.continue(stopped, {:approve, audit.run_id, "guide"}, services)
    expect_summary()
    :atomics.put(services.stop, 1, 0)
    assert {:ok, finished, "Summary"} = App.continue(stopped, {:approve, audit.run_id, "guide"}, services)
    assert finished.session.id == stopped.session.id
    refute_received {:signal, %{type: "example.guide.read"}}
  end

  test "an unmatched call, cancellation, denial or empty budget never starts another call", %{services: services} do
    script_limit()
    assert {:ok, app, ""} = App.start(App.new(unique_id("stop"), 3), services)
    grant = {:approve, hd(app.audit).run_id, "guide"}

    entries =
      Enum.reject(
        Thread.to_list(app.session.thread),
        &(&1.payload["tool_call_id"] == "guide" and &1.kind == :ai_message)
      )

    incomplete = %{app | session: Session.append(Session.new(id: app.session.id), entries)}
    assert {:stop, :invalid_grant, _} = App.continue(incomplete, grant, services)

    for decision <- [:cancelled, :denied] do
      assert {:stop, ^decision, stopped} = App.continue(app, decision, services)
      assert {:stop, ^decision, ^stopped} = App.continue(stopped, grant, services)
    end

    script_limit()
    assert {:ok, exhausted, ""} = App.start(App.new(unique_id("exhausted"), 2), services)
    assert exhausted.remaining == 0

    assert {:stop, :exhausted, ^exhausted} =
             App.continue(exhausted, {:approve, hd(exhausted.audit).run_id, "guide"}, services)
  end

  defp script_limit do
    expect(ReqLLM, :generate_text, 2, fn model, context, _ ->
      case List.last(context.messages) do
        %{role: :user} -> read(model, context, "private", "private.txt")
        %{role: :tool, tool_call_id: "private"} -> read(model, context, "guide", "README.md")
      end
    end)
  end

  defp read(model, context, id, path) do
    call = ReqLLM.ToolCall.new(id, "read_guide", JSON.encode!(%{path: path}))
    {:ok, AIModel.tool_response(model, context, [call], id)}
  end

  defp expect_summary do
    expect(ReqLLM, :generate_text, fn model, context, opts ->
      assert [
               %{role: :system},
               %{role: :assistant, tool_calls: [call]},
               %{role: :tool, tool_call_id: "guide"} = tool,
               %{role: :user}
             ] = context.messages

      assert call.id == "guide"
      assert ReqLLM.ToolCall.name(call) == "read_guide"
      assert ReqLLM.ToolCall.args_map(call) == %{"path" => "README.md"}
      assert tool.metadata.tool_output == %{"title" => @title}
      refute inspect(context.messages) =~ ~r/private.txt|failed input|blocked text/
      assert Keyword.get(opts, :tools, []) == []
      {:ok, AIModel.text_response(model, context, "Summary")}
    end)
  end

  defp with_failed_request(session) do
    refs = %{run_id: "other", request_id: "failed"}
    {:ok, session} = Projection.append(session, %{role: :user, content: "failed input"}, refs)
    Projection.observe(session, :ai_request_outcome, %{status: :failed}, refs)
  end

  defp assert_outcome(app, audit) do
    outcome = List.last(Thread.to_list(app.session.thread))
    assert outcome.kind == :ai_request_outcome
    assert outcome.payload["status"] == "blocked"
    assert outcome.payload["reason"] == audit.reason
    assert outcome.payload["reason_code"] == Atom.to_string(audit.reason_code)
    assert outcome.payload["model_calls"] == audit.model_calls
    assert outcome.payload["usage"]["input_tokens"] == audit.usage.input_tokens
  end
end
