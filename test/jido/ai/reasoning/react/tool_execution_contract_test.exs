defmodule Jido.AI.Reasoning.ReAct.ToolExecutionContractTest do
  use Covenant.Case, component: "jido.ai.react", async: false

  import Mimic
  import Jido.Test.AI.ReActRuntime

  alias Jido.AgentServer, as: Server
  alias Jido.AI.Reasoning.Actions.StartRequest
  alias Jido.AI.Reasoning.ReAct.ToolRound
  alias Jido.Test.AgentServer.Assertions
  alias Jido.Test.AI.{SimpleAgent, Tools}

  setup :set_mimic_global
  setup :verify_on_exit!

  @moduletag :tmp_dir
  @moduletag obligation: ["jido.ai.react.I1", "jido.ai.react.I2", "jido.ai.react.I4", "jido.ai.react.I7"]

  test "a slow sequential call cannot start the next tool past the deadline" do
    owner = self()

    stub(Tools.Add, :run, fn _, %{jido_tool_call_id: id} ->
      send(owner, {:started, id})
      if id == "write", do: Process.sleep(1_050)
      {:ok, %{value: 5}}
    end)

    expect(ReqLLM, :generate_text, fn model, context, _ ->
      {:ok, tool_response(model, context, batch(), "tools")}
    end)

    agent = SimpleAgent.instantiate!(id: "elapsed")
    params = %{input: "Do both", limits: %{elapsed_ms: 1_000}, tool_policy: %{execution: :sequential}}
    assert {:ok, result, _} = run(agent, params)
    assert_received {:started, "write"}
    refute_received {:started, "read"}
    assert %{status: :blocked, reason_code: :limits, tool_calls: 1, model_calls: 1} = result
  end

  for policy <- [%{}, %{execution: :sequential}] do
    @tag policy: policy
    test "execution order with four workers and #{inspect(policy)}", c do
      owner = self()
      path = Path.join(c.tmp_dir, "value")
      File.write!(path, "0")

      stub(Tools.Add, :run, fn _, %{jido_tool_call_id: id} ->
        send(owner, {:started, id, self()})

        if id == "write" do
          assert_receive :release, 5_000
          File.write!(path, "5")
        end

        {:ok, %{value: String.to_integer(File.read!(path))}}
      end)

      turn = turn(c.policy)
      assert {:ok, graph} = ToolRound.build(turn, %{})
      task = Task.async(fn -> Jido.Exec.run(graph, %{turn: turn}, %{}, max_concurrency: 4) end)
      assert_receive {:started, "write", writer}, 5_000

      if c.policy[:execution] == :sequential do
        refute_receive {:started, "read", _}, 100
        send(writer, :release)
        assert_receive {:started, "read", _}, 5_000
      else
        assert_receive {:started, "read", _}, 5_000
        send(writer, :release)
      end

      assert {:ok, %{turn: %{tool_attempts: [first, second], tool_call_count: 2, tool_rounds: 1}}} = Task.await(task)
      assert [first.tool_call_id, second.tool_call_id] == ["write", "read"]
      if c.policy[:execution] == :sequential, do: assert(second.output == %{"value" => 5})
      refute_received {:started, _, _}
    end

    @tag policy: policy
    test "an inner tool exit is recorded and the next call runs with #{inspect(policy)}", c do
      owner = self()

      stub(Tools.Add, :run, fn _, %{jido_tool_call_id: id} ->
        send(owner, {:ran, id})
        if id == "write", do: exit(:boom)
        {:ok, %{value: 5}}
      end)

      assert {:ok, %{tool_attempts: [first, second]}, _} = ToolRound.run(turn(c.policy), %{})
      assert {first.status, second.status} == {:error, :ok}
      assert_received {:ran, "write"}
      assert_received {:ran, "read"}
    end

    @tag policy: policy
    test "a bad second call or a short budget starts no tools with #{inspect(policy)}", c do
      reject(&Tools.Add.run/2)
      turn = turn(c.policy)
      [first, second] = turn.model_outcome.tool_calls
      invalid = put_in(turn.model_outcome.tool_calls, [first, %{second | name: "missing"}])
      assert {:error, {:unknown_tool, "missing"}} = ToolRound.run(invalid, %{})

      expect(ReqLLM, :generate_text, fn model, context, _ ->
        {:ok, tool_response(model, context, batch(), "tools")}
      end)

      agent = SimpleAgent.instantiate!(id: "limited")
      params = %{input: "Do both", limits: %{tool_calls: 1}, tool_policy: c.policy}
      assert {:ok, %{status: :blocked, reason_code: :limits, tool_calls: 0}, _} = run(agent, params)
    end

    @tag policy: policy
    test "cancelling a reviewed batch with #{inspect(policy)} starts no tools", c do
      reject(&Tools.Add.run/2)

      expect(ReqLLM, :generate_text, fn model, context, _ ->
        {:ok, tool_response(model, context, batch(), "tools")}
      end)

      {_, server, _, _} = start_persisted_agent(c.tmp_dir, "cancel")
      params = %{input: "Do both", review_tools: true, tool_policy: c.policy}
      pending = Server.submit(server, SimpleAgent.request_signal!(params))
      assert {:ok, %{status: :waiting}} = Server.await(pending)
      wait = waiting(server)
      assert :ok = Server.cancel_turn(server, pending.turn_id)
      approval = Jido.Signal.new!("jido.ai.review.approved", review_match(wait, "approved"), source: "/tests")
      Server.call(server, approval)
      assert Server.status(server).waits == []
      assert Server.snapshot(server).agent.state.session == nil
    end
  end

  defmodule OrderedAgent do
    use Jido.AI.Agent, name: "ordered_tools"

    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        tool_policy do
          execution(:sequential)
        end
      end

      tools do
        action Tools.Add
      end
    end
  end

  test "Agent order survives a group review and a request for parallel execution", c do
    {_, server, _, _} = start_persisted_agent(c.tmp_dir, "order-review", [], OrderedAgent)
    owner = self()
    path = Path.join(c.tmp_dir, "result")

    expect(Tools.Add, :run, 2, fn _, %{jido_tool_call_id: id} ->
      send(owner, {:executed, id})
      if id == "write", do: File.write!(path, "5")
      {:ok, %{value: String.to_integer(File.read!(path))}}
    end)

    expect(ReqLLM, :generate_text, 2, fn model, context, _ ->
      case for(%{role: :tool} = message <- context.messages, do: {message.tool_call_id, message.metadata.tool_output}) do
        [] ->
          {:ok, tool_response(model, context, batch(), "request")}

        [{"write", %{"value" => 5}}, {"read", %{"value" => 5}}] ->
          {:ok, response(model, context, "complete", "done")}
      end
    end)

    params = %{input: "Do both", tool_policy: %{execution: :parallel, review: ["add"]}}
    assert {:ok, %{params: %{tool_policy: %{execution: :sequential}}}} = OrderedAgent.preflight(params)
    pending = Server.submit(server, OrderedAgent.request_signal!(params))
    assert {:ok, %{status: :waiting}} = Server.await(pending)
    refute_received {:executed, _}
    approval = Jido.Signal.new!("jido.ai.review.approved", review_match(waiting(server), "approved"), source: "/tests")
    assert {:ok, %{reply: %{data: %{status: :completed, tool_calls: 2}}}} = Server.call(server, approval)
    assert_received {:executed, "write"}
    assert_received {:executed, "read"}
    refute_received {:executed, _}
  end

  for changed? <- [false, true] do
    @tag changed?: changed?
    test "recovery checks the first confirmed slot before continuing (changed=#{changed?})", c do
      {instance, server, _, address} = start_persisted_agent(c.tmp_dir, "order-replay")
      activation = Assertions.activation(server)
      owner = self()
      calls = :atomics.new(1, [])

      stub(Tools.Add, :run, fn %{left: left, right: right}, %{jido_tool_call_id: id} ->
        send(owner, {:executed, id})

        if id == "second-1" do
          ref = Process.monitor(server)
          assert_receive {:DOWN, ^ref, :process, ^server, _}, 10_000
          exit(:shutdown)
        end

        {:ok, %{value: left + right}}
      end)

      stub(ReqLLM, :generate_text, fn model, context, _ ->
        case roles(context) do
          [:system, :user] ->
            n = :atomics.add_get(calls, 1, 1)
            left = if c.changed? and n > 1, do: 9, else: 2
            first = ReqLLM.ToolCall.new("first-#{n}", "add", ~s({"left":#{left},"right":3}))
            second = ReqLLM.ToolCall.new("second-#{n}", "add", ~s({"left":1,"right":3}))
            {:ok, tool_response(model, context, [first, second], "tools-#{n}")}

          [:system, :user, :assistant, :tool, :tool] ->
            send(
              owner,
              {:outputs, for(%{role: :tool} = m <- context.messages, do: {m.tool_call_id, m.metadata.tool_output})}
            )

            {:ok, response(model, context, "done", "final")}
        end
      end)

      params = %{input: "Do both", tool_policy: %{execution: :sequential}}
      pending = Server.submit(server, SimpleAgent.request_signal!(params), result_handoff: true)
      assert_receive {:executed, "first-1"}, 5_000
      assert_receive {:executed, "second-1"}, 5_000
      Process.exit(server, :kill)
      assert {:error, %Jido.Error.ExecutionError{}} = Server.await(pending)
      restored = Assertions.replacement(activation, server, timeout: 10_000)
      assert {:ok, _} = Server.quiesce(restored, timeout: 10_000)
      assert :atomics.get(calls, 1) == 2
      assert {:ok, result} = Jido.turn_result(instance, address, pending.turn_id)

      if c.changed? do
        assert result.status == :failed
        assert Server.snapshot(restored).agent.state.session == nil
        refute_received {:outputs, _}
      else
        assert result.status == :committed
        assert_received {:executed, "second-2"}
        assert_received {:outputs, [{"first-2", %{"value" => 5}}, {"second-2", %{"value" => 4}}]}
      end

      refute_received {:executed, _}
    end
  end

  defp turn(policy) do
    assert {:ok, turn} =
             StartRequest.run(
               %{
                 input: "Change the file then read it",
                 instructions: "Use the tools",
                 model: "openai:gpt-4o-mini",
                 options: %{},
                 max_model_calls: 2,
                 context_window: %{}
               },
               %{}
             )

    calls = for id <- ["write", "read"], do: %{id: id, name: "add", arguments: %{"left" => 2, "right" => 3}}
    %{turn | tools: [Tools.Add], tool_selection: policy, model_outcome: %{tool_calls: calls}}
  end

  defp batch do
    for id <- ["write", "read"], do: ReqLLM.ToolCall.new(id, "add", ~s({"left":2,"right":3}))
  end
end
