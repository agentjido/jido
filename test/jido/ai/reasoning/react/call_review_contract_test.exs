defmodule Jido.AI.Reasoning.ReAct.CallReviewContractTest do
  use Covenant.Case, component: "jido.ai.react", async: false

  import Mimic
  import Jido.Test.AI.ReActRuntime

  alias Jido.AgentServer, as: Server
  alias Jido.Test.AI.Tools

  @moduletag :tmp_dir
  @moduletag obligation: ["jido.ai.react.I3", "jido.ai.react.I4", "jido.ai.react.I6", "jido.ai.react.I7"]
  setup :set_mimic_global
  setup :verify_on_exit!

  @policy %{execution: :sequential, review: ["edit"], review_scope: :call, on_denial: :continue}

  defmodule Edit do
    use Jido.Action,
      name: "edit",
      description: "Apply an edit",
      schema: Jido.Joi.object(%{line: Jido.Joi.integer()})

    def run(%{line: line}, context) do
      send(__MODULE__, {:edited, context.jido_tool_call_id, line})
      {:ok, %{edited: line}}
    end
  end

  defmodule ReviewAgent do
    use Jido.AI.Agent, name: "call_review"

    ai do
      reasoning Jido.AI.Reasoning.ReAct

      tools do
        action Tools.Add
        action Edit
      end
    end
  end

  setup do
    Process.register(self(), Edit)
    owner = self()

    stub(Tools.Add, :run, fn %{left: left, right: right}, context ->
      send(owner, {:read, context.jido_tool_call_id})
      {:ok, %{value: left + right}}
    end)

    :ok
  end

  for decision <- ["approved", "denied"] do
    @tag decision: decision
    test "#{decision} applies to one saved edit and preserves call order across restart", c do
      script([read("before"), edit("first", 1), edit("second", 2), read("after")])
      {instance, server, address, first} = start_review(c.tmp_dir)
      match = review_match(first, c.decision)
      assert %{tool_round: 1, position: 1, tool_call_id: "first"} = match
      assert_received {:read, "before"}
      refute_received {:read, _}
      refute_received {:edited, _, _}
      assert_review_signal(match)

      for key <- [:review_id, :run_id, :request_id, :tool_round, :position, :tool_call_id] do
        Server.call(server, signal(c.decision, Map.put(match, key, "wrong")))
        assert waiting(server).id == first.id
      end

      assert {:ok, %{status: :waiting}} = Server.call(server, signal(c.decision, match))
      second = waiting(server)
      second_match = review_match(second, "denied")
      assert %{tool_round: 1, position: 2, tool_call_id: "second"} = second_match
      refute first.id == second.id
      refute match.review_id == second_match.review_id
      assert_review_signal(second_match)

      if c.decision == "approved", do: assert_received({:edited, "first", 1})
      refute_received {:edited, _, _}
      refute_received {:read, _}

      root = Jido.Test.AgentServer.Assertions.activation(server)
      assert :ok = DynamicSupervisor.terminate_child(Jido.Instance.Names.agent_supervisor(instance), root)
      assert {:ok, restored} = Jido.activate_agent(instance, address)
      assert :ok = Server.await_ready(restored)
      assert waiting(restored).id == second.id

      Server.call(restored, signal("approved", match))
      assert waiting(restored).id == second.id

      assert {:ok, %{status: :committed, reply: %{data: result}}} =
               Server.call(restored, signal("denied", second_match), 10_000)

      assert %{status: :completed, model_calls: 2, tool_rounds: 1, tool_calls: 4} = result
      assert result.tool_errors == if(c.decision == "approved", do: 1, else: 2)
      assert_received {:read, "after"}
      assert_received {:model_results, outputs}

      assert [{"before", %{"value" => 3}}, {"first", first_result}, {"second", refusal}, {"after", %{"value" => 3}}] =
               outputs

      assert %{"error" => %{"type" => "tool_review_denied", "retryable" => false}} = refusal
      assert first_result == if(c.decision == "approved", do: %{"edited" => 1}, else: refusal)
      refute inspect(outputs) =~ "private note"
      assert [_, _, denied, _] = result.tool_attempts
      assert %{review: %{required: true, status: :denied}, execution_status: :skipped, effects_count: 0} = denied

      thread = Server.snapshot(restored).agent.state.session.thread
      reviews = Enum.map(Jido.Thread.filter_by_kind(thread, :ai_review), & &1.payload)
      assert Enum.map(reviews, & &1["status"]) == ["requested", c.decision, "requested", "denied"]
      assert Enum.map(reviews, & &1["tool_call_id"]) == ["first", "first", "second", "second"]
      assert Enum.map(reviews, & &1["position"]) == [1, 1, 2, 2]

      Server.call(restored, signal("approved", second_match))
      refute_received {:edited, _, _}
      refute_received {:read, _}
      refute_received {:model_results, _}
    end
  end

  test "per-call review stops by default on human denial", c do
    script([edit("first", 1), read("after")])
    {_, server, _, wait} = start_review(c.tmp_dir, Map.delete(@policy, :on_denial))

    assert {:ok, %{reply: %{data: %{status: :blocked, reason_code: :review, tool_calls: 0}}}} =
             Server.call(server, signal("denied", review_match(wait, "denied")))

    refute_received {:edited, _, _}
    refute_received {:read, _}
    refute_received {:model_results, _}
  end

  test "cancellation cannot become a refusal that allows another call", c do
    script([edit("first", 1), read("after")])
    {_, server, _, wait} = start_review(c.tmp_dir)
    assert :ok = Server.cancel_turn(server, Server.status(server).active_turn_id)
    Server.call(server, signal("denied", review_match(wait, "denied")))
    refute_received {:edited, _, _}
    refute_received {:read, _}
    refute_received {:model_results, _}
    assert Server.snapshot(server).agent.state.session == nil
  end

  @tag obligation: ["jido.ai.react.I5", "jido.ai.react.I7"]
  test "a refusal counts toward the call limit and repeated batch detection", c do
    expect(ReqLLM, :generate_text, 3, fn model, context, _ ->
      count = Enum.count(context.messages, &(&1.role == :tool))
      if count == 2, do: assert(message_text(List.last(context.messages)) =~ "tool calls repeated")
      {:ok, tool_response(model, context, [edit("edit-#{count}", 1)], "repeat-#{count}")}
    end)

    {_, server, _, first} = start_review(c.tmp_dir, @policy, %{tool_calls: 2})
    assert {:ok, %{status: :waiting}} = Server.call(server, signal("denied", review_match(first, "denied")), 10_000)
    second = review_match(waiting(server), "denied")
    assert %{tool_round: 2, position: 0, tool_call_id: "edit-1"} = second
    assert {:ok, %{reply: %{data: result}}} = Server.call(server, signal("denied", second), 10_000)
    assert %{status: :blocked, reason_code: :limits, tool_calls: 2, tool_errors: 2, tool_rounds: 2} = result
    assert result.tool_cycles >= 1
    refute_received {:edited, _, _}
  end

  test "each per-call action keeps its position in the telemetry index" do
    calls = for id <- ["first", "second"], do: %{id: id, name: "add", arguments: %{"left" => 1, "right" => 2}}
    turn = %{tools: [Tools.Add], tool_position: 1, tool_selection: @policy, model_outcome: %{tool_calls: calls}}
    assert {:ok, graph} = Jido.AI.Reasoning.ReAct.ToolRound.build(turn, %{})
    assert Map.has_key?(graph.components, "tool_1")
    refute Map.has_key?(graph.components, "tool_0")
  end

  test "the deadline between a read and a reviewed edit stops before the wait", c do
    owner = self()

    stub(Tools.Add, :run, fn _, _ ->
      send(owner, :read_started)
      Process.sleep(2_050)
      {:ok, %{value: 3}}
    end)

    script([read("before"), edit("later", 1)])
    {_, server, _, _} = start_persisted_agent(c.tmp_dir, "elapsed", [], ReviewAgent)
    dispatch = {:named, target: {:name, Edit}, delivery_mode: :async}

    request =
      ReviewAgent.request_signal!(%{input: "Read then edit", tool_policy: @policy, limits: %{elapsed_ms: 2_000}})

    pending = Server.submit(server, request, context: %{jido_ai_dispatch: dispatch})
    assert_receive :read_started, 5_000
    assert {:ok, %{status: :committed, reply: %{data: result}}} = Server.await(pending, 10_000)
    assert %{status: :blocked, reason_code: :limits, model_calls: 1, tool_calls: 1} = result
    assert Server.status(server).waits == []
    refute_received {:edited, _, _}
    refute_received {:model_results, _}
    refute_received {:signal, %{type: "jido.ai.review.requested"}}
    thread = Server.snapshot(server).agent.state.session.thread
    assert [] == Jido.Thread.filter_by_kind(thread, :ai_review)

    assert [%{payload: %{"status" => "blocked", "reason_code" => "limits"}}] =
             Jido.Thread.filter_by_kind(thread, :ai_request_outcome)
  end

  test "expiry and exhausted budgets are terminal even when denial would continue" do
    turn = %{
      run_id: "run",
      request_id: "request",
      review_id: "review:run:1:0",
      tool_selection: @policy,
      tool_position: 0,
      tool_rounds: 0,
      model_outcome: %{tool_calls: [%{id: "first", name: "edit"}]},
      session: Jido.Session.encode(Jido.Session.new(id: "review-limits")),
      started_at_ms: 1,
      max_elapsed_ms: 1
    }

    for {selected, code} <- [{"expired", :review}, {"approved", :limits}, {"denied", :limits}] do
      params = %{turn: turn, decision: %{selected: selected}, routes: %{}}

      assert {:ok, %{kind: :complete, output: %{result: %{status: :blocked, reason_code: ^code}}}} =
               Jido.AI.Reasoning.ReAct.Actions.ResolveToolReview.run(params, %{})
    end
  end

  defp start_review(path, policy \\ @policy, limits \\ %{}) do
    {instance, server, _, address} = start_persisted_agent(path, "individual", [], ReviewAgent)
    dispatch = {:named, target: {:name, Edit}, delivery_mode: :async}
    request = ReviewAgent.request_signal!(%{input: "Review the edits", tool_policy: policy, limits: limits})
    pending = Server.submit(server, request, context: %{jido_ai_dispatch: dispatch})
    assert {:ok, %{status: :waiting}} = Server.await(pending, 10_000)
    {instance, server, address, waiting(server)}
  end

  defp assert_review_signal(match) do
    assert_receive {:signal, %Jido.Signal{type: "jido.ai.review.requested", data: data}}, 2_000
    assert Map.take(data, Map.keys(match)) == match
    assert [%{id: id}] = data.tool_calls
    assert id == match.tool_call_id
  end

  defp signal(decision, match) do
    Jido.Signal.new!("jido.ai.review.#{decision}", Map.put(match, :reason, "private note"), source: "/tests")
  end

  defp script(calls) do
    owner = self()

    stub(ReqLLM, :generate_text, fn model, context, _ ->
      case for(%{role: :tool} = msg <- context.messages, do: {msg.tool_call_id, msg.metadata.tool_output}) do
        [] ->
          {:ok, tool_response(model, context, calls, "batch")}

        outputs ->
          send(owner, {:model_results, outputs})
          {:ok, response(model, context, "Done", "done")}
      end
    end)
  end

  defp read(id), do: ReqLLM.ToolCall.new(id, "add", ~s({"left":1,"right":2}))
  defp edit(id, line), do: ReqLLM.ToolCall.new(id, "edit", ~s({"line":#{line}}))
end
