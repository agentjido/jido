defmodule Jido.AI.Reasoning.ReAct.ToolSourceAliasTest do
  use Covenant.Case, component: "jido.ai.react", async: false

  import Mimic
  import Jido.Test.AI.ReActRuntime

  alias Jido.Test.AI.SimpleAgent

  @moduletag obligation: "jido.ai.react.I1"

  defmodule Lookup do
    @behaviour Jido.AI.ToolSource

    @impl true
    def list_tools(ref, _) do
      tools =
        for {{^ref, name}, field, _, _, _} <- :ets.tab2list(__MODULE__) do
          %{
            name: name,
            description: "Lookup by #{field}",
            parameter_schema: %{
              "type" => "object",
              "properties" => %{field => %{"type" => "string"}},
              "required" => [field],
              "additionalProperties" => false
            }
          }
        end

      {:ok, tools}
    end

    @impl true
    def run_tool(%{id: id, name: name, arguments: args}, ref, _) do
      key = {ref, name}

      with [{^key, field, route, token, owner}] <- :ets.lookup(__MODULE__, key),
           %{^field => value} when is_binary(value) and map_size(args) == 1 <- args do
        {:ok, worker} =
          Task.Supervisor.start_child(__MODULE__.Jobs, fn ->
            receive do
              :finish -> send(owner, {:completed, id, value})
            end
          end)

        send(owner, {:lookup, id, route, token, value, worker})
        {:ok, %{submitted: id}}
      else
        _ -> {:error, :invalid_lookup}
      end
    end
  end

  setup :set_mimic_global
  setup :verify_on_exit!

  setup do
    start_supervised!({Task.Supervisor, name: Lookup.Jobs})
    :ets.new(Lookup, [:named_table, :protected])

    :ets.insert(Lookup, [
      {{"call-42", "by_name"}, "name", "private-directory", "private-token", self()},
      {{"call-42", "by_id"}, "id", "private-ledger", "private-token", self()}
    ])

    %{agent: SimpleAgent.instantiate!(id: "lookup"), host: %{jido_ai_tool_sources: [{Lookup, "call-42"}]}}
  end

  test "one Action and two aliases retain their public definitions and use separate bindings", c do
    assert {:ok, tools} = Jido.AI.ToolSource.load(c.host)
    assert Enum.all?(tools, &(&1.source.config == "call-42"))
    assert_public(tools)

    expect(ReqLLM, :generate_text, 2, fn model, context, opts ->
      assert_public({context, opts})

      case roles(context) do
        [:system, :user] ->
          definitions = Map.new(opts[:tools], &{&1.name, &1})
          assert Enum.sort(Map.keys(definitions)) == ["add", "by_id", "by_name"]

          for field <- ["id", "name"] do
            tool = Map.fetch!(definitions, "by_" <> field)
            assert tool.description == "Lookup by " <> field

            assert tool.parameter_schema == %{
                     "type" => "object",
                     "properties" => %{field => %{"type" => "string"}},
                     "required" => [field],
                     "additionalProperties" => false
                   }
          end

          calls = [
            ReqLLM.ToolCall.new("a", "by_id", ~s({"id":"42"})),
            ReqLLM.ToolCall.new("b", "by_name", ~s({"name":"Kim"}))
          ]

          {:ok, tool_response(model, context, calls, "both")}

        [:system, :user, :assistant, :tool, :tool] ->
          {:ok, response(model, context, "Submitted", "done")}
      end
    end)

    assert {:ok, %{status: :completed, tool_errors: 0}, agent} =
             run(c.agent, %{input: "Lookup both", tool_policy: %{visible: ["add", "by_id", "by_name"]}},
               context: c.host
             )

    assert_received {:lookup, "a", "private-ledger", "private-token", "42", _}
    assert_received {:lookup, "b", "private-directory", "private-token", "Kim", _}
    assert_public(agent.state.session)
  end

  test "a hidden sibling cannot execute even with valid arguments", c do
    expect(ReqLLM, :generate_text, fn model, context, opts ->
      assert Enum.map(opts[:tools], & &1.name) == ["by_id"]
      call = ReqLLM.ToolCall.new("hidden", "by_name", ~s({"name":"Kim"}))
      {:ok, tool_response(model, context, [call], "hidden")}
    end)

    assert {:ok, %{status: :blocked, tool_calls: 0}, _} =
             run(c.agent, %{input: "Lookup", limits: %{retries: 0}, tool_policy: %{visible: ["by_id"]}},
               context: c.host
             )

    refute_received {:lookup, _, _, _, _, _}
  end

  test "a grant must still exist for the same voice call at dispatch", c do
    assert {:ok, [_, _]} = Jido.AI.ToolSource.load(c.host)
    call = %{id: "a", name: "by_id", arguments: %{"id" => "42"}}
    assert {:error, :invalid_lookup} = Lookup.run_tool(call, "another-call", %{})
    :ets.delete(Lookup, {"call-42", "by_id"})
    assert {:error, :invalid_lookup} = Lookup.run_tool(call, "call-42", %{})
    refute_received {:lookup, _, _, _, _, _}
  end

  test "the host rejects the sibling schema, invalid types and extra fields before dispatch", c do
    expect(ReqLLM, :generate_text, 2, fn model, context, _ ->
      case roles(context) do
        [:system, :user] ->
          calls = [
            ReqLLM.ToolCall.new("wrong", "by_id", ~s({"name":"Kim"})),
            ReqLLM.ToolCall.new("type", "by_id", ~s({"id":42})),
            ReqLLM.ToolCall.new("extra", "by_id", ~s({"id":"42","name":"Kim"}))
          ]

          {:ok, tool_response(model, context, calls, "invalid")}

        _ ->
          {:ok, response(model, context, "Invalid", "done")}
      end
    end)

    assert {:ok, %{tool_errors: 3}, _} = run(c.agent, %{input: "Lookup"}, context: c.host)
    refute_received {:lookup, _, _, _, _, _}
  end

  test "a host job can finish once after the streaming caller stops", c do
    owner = self()

    expect(ReqLLM, :stream_text, 2, fn model, context, _ ->
      case roles(context) do
        [:system, :user] ->
          call = ReqLLM.ToolCall.new("job-1", "by_id", ~s({"id":"42"}))
          complete = tool_response(model, context, [call], "streamed")
          {:ok, ReqLLM.Cache.stream_response(complete, ReqLLM.model!(model), context)}

        [:system, :user, :assistant, :tool] ->
          send(owner, {:ack, List.last(context.messages)})

          receive do
            :stop -> {:error, :cancelled}
          after
            5000 -> {:error, :timeout}
          end
      end
    end)

    caller = Task.async(fn -> run(c.agent, %{input: "Lookup", stream: true}, context: c.host) end)
    assert_receive {:lookup, "job-1", "private-ledger", "private-token", "42", worker}, 3000
    assert_receive {:ack, %{tool_call_id: "job-1", metadata: %{tool_output: %{"submitted" => "job-1"}}}}, 3000
    assert nil == Task.shutdown(caller, :brutal_kill)
    monitor = Process.monitor(worker)
    send(worker, :finish)
    assert_receive {:completed, "job-1", "42"}, 1000
    assert_receive {:DOWN, ^monitor, :process, ^worker, :normal}, 1000
    refute_received {:lookup, _, _, _, _, _}
    refute_received {:completed, _, _}
  end

  defp assert_public(term) do
    refute :erlang.term_to_binary(term) =~ "private-"
  end
end
