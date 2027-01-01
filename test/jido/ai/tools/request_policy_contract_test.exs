defmodule Jido.AI.Tools.RequestPolicyContractTest do
  use Covenant.Case, component: "jido.ai.tools", async: true

  alias Jido.AI.{RequestPolicy, Toolset}
  alias Jido.Test.AI.Tools

  defmodule ToolThenAnswer do
    @moduledoc false
    @behaviour Jido.AI.InferenceClient

    @handled [generate_text: 3]

    @impl true
    def generate_text(model, context, _options) do
      called? = context.tools == [] or Enum.any?(ReqLLM.Context.to_list(context), &(&1.role == :tool))

      message =
        if called? do
          ReqLLM.Context.assistant("Done.")
        else
          call = ReqLLM.ToolCall.new("call-1", "add", ~s({"left":1,"right":2}))
          ReqLLM.Context.assistant("", tool_calls: [call])
        end

      {:ok,
       %ReqLLM.Response{
         id: "response-#{System.unique_integer([:positive])}",
         model: model,
         context: ReqLLM.Context.append(context, message),
         message: message,
         stream?: false
       }}
    end

    for {name, arity} <- Jido.AI.InferenceClient.behaviour_info(:callbacks),
        {name, arity} not in @handled do
      @impl true
      def unquote(name)(unquote_splicing(Macro.generate_arguments(arity, __MODULE__))),
        do: {:error, :not_supported}
    end
  end

  defmodule ReviewedAgent do
    @moduledoc false
    use Jido.AI.Agent, name: "request_policy_reviewed"

    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        tool_policy do
          review(["add"])
        end
      end

      tools do
        action Tools.Add
        action Tools.Multiply
      end
    end
  end

  defmodule ReviewAllAgent do
    @moduledoc false
    use Jido.AI.Agent, name: "request_policy_review_all"

    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        review_tools(true)
      end

      tools do
        action Tools.Add
      end
    end
  end

  defmodule BoundedAgent do
    @moduledoc false
    use Jido.AI.Agent, name: "request_policy_bounded"

    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        instructions "Agent instructions."

        limits do
          model_calls 6
          tool_rounds 6
          elapsed_ms(30_000)
          total_tokens(100)
        end
      end
    end
  end

  defmodule PolicyFlow do
    alias Jido.Joi

    use Jido.Flow,
      id: "test/ai-policy-flow",
      name: "ai_policy_flow",
      schema:
        Joi.object(%{
          input: Joi.string(),
          instructions: Joi.string(),
          limits: Joi.map(),
          tool_policy:
            Joi.object(%{requirement: Joi.enum([:optional, :required, :disabled])}, unrecognized_keys: :error)
        }),
      output_schema: Joi.object(%{state: Joi.map(), response: Joi.map()})

    flow do
      step "reply", params <- input(), inline: [context: context] do
        {:ok, %{state: context.agent_state, response: params}}
      end

      output result("reply")
    end
  end

  defmodule CustomAgent do
    use Jido.AI.Agent, name: "request_policy_custom"

    ai do
      reasoning PolicyFlow do
        instructions "Agent instructions."
        limits %{model_calls: 6, tool_rounds: 4}
        tool_policy(%{requirement: :disabled})
      end
    end
  end

  defmodule OpenAgent do
    @moduledoc false
    use Jido.AI.Agent, name: "request_policy_open"

    ai do
      reasoning Jido.AI.Reasoning.ReAct
    end
  end

  defp ask(module, data) do
    agent = module.instantiate!(id: "request-policy-#{System.unique_integer([:positive])}")

    {:ok, _agent, [%{signal: reply}]} =
      module.cmd(agent, module.request_signal!(data), context: %{jido_ai_inference_client: ToolThenAnswer})

    reply.data
  end

  @tag obligation: "jido.ai.tools.I3"
  test "the selected custom Flow receives protected input in direct and live requests" do
    data = %{
      input: "go",
      instructions: "Request instructions.",
      limits: %{model_calls: 2, tool_rounds: 8},
      tool_policy: %{requirement: :required}
    }

    expected = %{
      input: "go",
      instructions: "Agent instructions.",
      limits: %{model_calls: 2, tool_rounds: 4},
      tool_policy: %{requirement: :disabled}
    }

    request = CustomAgent.request_signal!(data)

    assert {:ok, %{params: ^expected}} = CustomAgent.preflight(data)

    assert {:ok, _, [%{signal: %{data: direct}}]} =
             CustomAgent.cmd(CustomAgent.instantiate!(id: "direct-policy"), request)

    assert {:ok, %{status: :committed, reply: %{data: live}}} = live_request(request)
    assert direct == expected
    assert live == expected

    assert {:ok, %{response: ^data}} = Jido.Exec.run(PolicyFlow, data, %{agent_state: %{}})
  end

  @tag obligation: "jido.ai.tools.I3"
  test "Agent policy preserves validation errors on request fields" do
    data = %{input: "go", instructions: 42, tool_policy: %{requirement: :optional}}

    assert {:error, _reason} = CustomAgent.preflight(data)

    assert {:error, %{details: %{phase: :flow_input}}} =
             CustomAgent.cmd(CustomAgent.instantiate!(id: "invalid-policy"), CustomAgent.request_signal!(data))
  end

  defp live_request(request) do
    instance = :ai_custom_request_policy_test
    start_supervised!({Jido, name: instance, namespace: Atom.to_string(instance)})
    {:ok, server} = Jido.start_agent(instance, CustomAgent, id: "policy")
    :ok = Jido.AgentServer.await_ready(server)
    Jido.AgentServer.call(server, request)
  end

  describe "a request against Agent review" do
    @tag obligation: "jido.ai.tools.I3"
    test "review_tools preserves custom input shape and rejects invalid tool policies" do
      params = %{input: "go", review_tools: true}
      assert RequestPolicy.narrow(params, %{review_tools: true}, %{}) == params

      for invalid <- [42, %{review_scope: :none}, %{on_denial: :allow}] do
        assert {:error, _} = ReviewAllAgent.preflight(%{input: "go", tool_policy: invalid})
      end
    end

    @tag obligation: "jido.ai.tools.I3"
    test "cannot relax an Agent's review or denial policy" do
      continuing = %{execution: :sequential, review_scope: :call, on_denial: :continue}

      for agent <- [ReviewedAgent, ReviewAllAgent] do
        assert {:ok, %{params: %{tool_policy: policy}}} = agent.preflight(%{input: "go", tool_policy: continuing})
        assert Map.get(policy, :review_scope, :group) == :group
        assert Map.get(policy, :on_denial, :stop) == :stop
      end

      mandatory = Map.put(continuing, :review, ["add"])

      assert %{review_scope: :call, on_denial: :continue, execution: :sequential} =
               Toolset.narrow_policy(mandatory, %{review_scope: :group, execution: :parallel})

      assert %{on_denial: :stop} = Toolset.narrow_policy(mandatory, %{on_denial: :stop})
      terminal = Map.delete(mandatory, :on_denial)
      refute Map.has_key?(Toolset.narrow_policy(terminal, continuing), :on_denial)
    end

    @tag obligation: "jido.ai.tools.I3"
    test "rejects ambiguous review configurations before any dispatch" do
      assert {:error, :call_review_requires_sequential_execution} = Toolset.select([Tools.Add], %{review_scope: :call})
      assert {:error, :continuation_requires_call_review} = Toolset.select([Tools.Add], %{on_denial: :continue})

      for invalid <- [%{on_denial: :skip}, %{review_scope: :tool}] do
        assert {:error, _} = OpenAgent.preflight(%{input: "go", tool_policy: invalid})
      end
    end

    @tag obligation: "jido.ai.tools.I3"
    test "can disable optional tools with inherited review" do
      policy = %{requirement: :disabled}

      assert {:ok, %{params: %{tool_policy: %{requirement: :disabled, review: []}}}} =
               ReviewedAgent.preflight(%{input: "go", tool_policy: policy})

      effective = Toolset.narrow_policy(%{review: ["add"]}, policy)
      assert {:ok, %{tools: [], review: []}} = Toolset.select([Tools.Add], effective)

      invalid = Toolset.narrow_policy(%{review: ["add"]}, %{requirement: :disabled, review: ["multiply"]})
      assert {:error, {:review_tool_not_visible, "multiply"}} = Toolset.select([Tools.Add, Tools.Multiply], invalid)

      assert %{status: :completed, tool_calls: 0} = ask(ReviewedAgent, %{input: "go", tool_policy: policy})
    end

    @tag obligation: "jido.ai.tools.I3"
    test "keeps review through an empty or unrelated tool_policy" do
      assert %{status: :blocked, reason_code: :review, tool_rounds: 0} = ask(ReviewedAgent, %{input: "go"})

      for tool_policy <- [%{}, %{review: []}, %{visible: ["add"]}, %{reason: "skip it"}] do
        assert %{status: :blocked, reason_code: :review, tool_rounds: 0} =
                 ask(ReviewedAgent, %{input: "go", tool_policy: tool_policy})
      end
    end

    @tag obligation: "jido.ai.tools.I3"
    test "cannot use string keys to get around the policy" do
      assert {:error, %{details: %{phase: :flow_input}}} =
               ReviewedAgent.cmd(
                 ReviewedAgent.instantiate!(id: "request-policy-string-keys"),
                 ReviewedAgent.request_signal!(%{:input => "go", "tool_policy" => %{}}),
                 context: %{jido_ai_inference_client: ToolThenAnswer}
               )

      assert {:error, %{details: %{phase: :flow_input}}} =
               BoundedAgent.cmd(
                 BoundedAgent.instantiate!(id: "request-policy-string-limits"),
                 BoundedAgent.request_signal!(%{input: "go", limits: %{"model_calls" => 16}}),
                 context: %{jido_ai_inference_client: ToolThenAnswer}
               )
    end

    @tag obligation: "jido.ai.tools.I3"
    test "keeps review_tools set on the Agent" do
      assert %{status: :blocked, reason_code: :review} =
               ask(ReviewAllAgent, %{input: "go", review_tools: false})
    end

    @tag obligation: "jido.ai.tools.I3"
    test "can hide a reviewed tool" do
      assert {:ok, %{params: %{tool_policy: policy}}} =
               ReviewedAgent.preflight(%{input: "go", tool_policy: %{hidden: ["add"]}})

      assert policy.review == []
      assert policy.hidden == ["add"]
    end

    @tag obligation: "jido.ai.tools.I3"
    test "can add review, and preflight reports the result" do
      assert {:ok, %{params: %{tool_policy: policy}}} =
               ReviewedAgent.preflight(%{input: "go", tool_policy: %{review: ["multiply"]}})

      assert policy.review == ["add", "multiply"]
    end
  end

  describe "a request against Agent limits" do
    @tag obligation: "jido.ai.tools.I3"
    test "keeps limits it leaves out" do
      assert {:ok, %{params: %{limits: limits}}} =
               BoundedAgent.preflight(%{input: "go", limits: %{model_calls: 2}})

      assert %{model_calls: 2, tool_rounds: 6, elapsed_ms: 30_000, total_tokens: 100} = limits
    end

    @tag obligation: "jido.ai.tools.I3"
    test "cannot raise or remove a limit" do
      assert {:ok, %{params: %{limits: limits}}} =
               BoundedAgent.preflight(%{
                 input: "go",
                 limits: %{model_calls: 16, tool_rounds: 8, total_tokens: nil}
               })

      assert %{model_calls: 6, tool_rounds: 6, total_tokens: 100} = limits
    end

    @tag obligation: "jido.ai.tools.I3"
    test "reaches the running request" do
      reply = ask(BoundedAgent, %{input: "go", limits: %{model_calls: 16, total_tokens: nil}})

      assert %{model_calls: 6, tool_rounds: 6, elapsed_ms: 30_000, total_tokens: 100} = reply.budget.limits

      reply = ask(BoundedAgent, %{input: "go", limits: %{model_calls: 2}})

      assert %{model_calls: 2, tool_rounds: 6, elapsed_ms: 30_000} = reply.budget.limits
    end

    @tag obligation: "jido.ai.tools.I3"
    test "stays free when the Agent sets none" do
      assert {:ok, %{params: %{limits: %{model_calls: 16, tool_rounds: 8}}}} =
               OpenAgent.preflight(%{input: "go", limits: %{model_calls: 16, tool_rounds: 8}})
    end

    @tag obligation: "jido.ai.tools.I3"
    test "accepts the highest request limits and rejects values above them" do
      highest = %{model_calls: 64, tool_rounds: 32, tool_calls: 64}

      assert {:ok, %{params: %{limits: %{model_calls: 64, tool_rounds: 32, tool_calls: 64}}}} =
               OpenAgent.preflight(%{input: "go", limits: highest})

      for {limit, value} <- [model_calls: 65, tool_rounds: 33, tool_calls: 65] do
        assert {:error, _reason} =
                 OpenAgent.preflight(%{input: "go", limits: Map.put(highest, limit, value)})
      end
    end
  end

  describe "a request against Agent instructions" do
    @tag obligation: "jido.ai.tools.I3"
    test "cannot replace them" do
      assert {:ok, %{params: %{instructions: "Agent instructions."}}} =
               BoundedAgent.preflight(%{input: "go", instructions: "Request instructions."})

      assert RequestPolicy.narrow(
               %{instructions: "Request instructions."},
               %{instructions: "Agent instructions."},
               %{instructions: "Request instructions."}
             ) == %{instructions: "Agent instructions."}
    end

    @tag obligation: "jido.ai.tools.I3"
    test "can set them when the Agent sets none" do
      assert {:ok, %{params: %{instructions: "Request instructions."}}} =
               OpenAgent.preflight(%{input: "go", instructions: "Request instructions."})
    end
  end

  @tag obligation: "jido.ai.tools.I3"
  test "model option keys are checked before reasoning for generation and streaming" do
    for stream <- [false, true] do
      for options <- [%{"unrecognized_model_option" => true}, %{:temperature => 0.1, "temperature" => 0.2}] do
        data = %{input: "go", options: options, stream: stream}
        assert {:error, preflight_error} = OpenAgent.preflight(data)
        assert Exception.message(preflight_error) =~ "options"

        assert {:error, %{details: %{phase: :flow_input}} = runtime_error} =
                 OpenAgent.cmd(OpenAgent.instantiate!(id: "options"), OpenAgent.request_signal!(data))

        assert Exception.message(runtime_error) =~ "options"
      end

      data = %{input: "go", options: %{"temperature" => 0.2, "provider_options" => %{"custom" => true}}, stream: stream}

      assert {:ok, %{params: %{options: %{temperature: 0.2, provider_options: %{"custom" => true}}}}} =
               OpenAgent.preflight(data)
    end
  end

  describe "requirement values" do
    @tag obligation: "jido.ai.tools.I3"
    test "reject :per_turn with the normal invalid-option error" do
      assert {:error, error} = OpenAgent.preflight(%{input: "go", tool_policy: %{requirement: :per_turn}})

      assert Exception.message(error) =~ "invalid enum value"
      assert Exception.message(error) =~ "tool_policy.requirement"
      assert {:error, {:invalid_tool_requirement, :per_turn}} = Toolset.select([Tools.Add], %{requirement: :per_turn})
    end
  end

  describe "narrow_policy/2" do
    @tag obligation: "jido.ai.tools.I3"
    test "a request can require ordering but cannot remove it" do
      sequential = %{execution: :sequential}

      for {agent, request} <- [{sequential, %{}}, {sequential, %{execution: :parallel}}, {%{}, sequential}] do
        assert %{execution: :sequential} = policy = Toolset.narrow_policy(agent, request)
        assert {:ok, %{execution: :sequential}} = Toolset.select([Tools.Add], policy)
      end

      assert {:error, {:invalid_tool_execution, :unordered}} =
               Toolset.select([Tools.Add], %{execution: :unordered})

      assert {:error, error} = OpenAgent.preflight(%{input: "go", tool_policy: %{execution: :unordered}})
      assert Exception.message(error) =~ "tool_policy.execution"
    end

    @tag obligation: "jido.ai.tools.I3"
    test "is unchanged by narrowing a policy with itself" do
      policy = %{visible: ["add"], hidden: ["multiply"], review: ["add"], requirement: :required, reason: "why"}

      assert Toolset.narrow_policy(policy, policy) == policy
    end

    @tag obligation: "jido.ai.tools.I3"
    test "never widens visibility" do
      tools = [Tools.Add, Tools.Multiply]

      agent = %{visible: ["add"]}
      assert {:ok, %{visible: ["add"]}} = Toolset.select(tools, Toolset.narrow_policy(agent, %{}))

      assert {:ok, %{visible: ["add"]}} =
               Toolset.select(tools, Toolset.narrow_policy(agent, %{visible: ["add", "multiply"]}))

      assert {:ok, %{visible: []}} =
               Toolset.select(tools, Toolset.narrow_policy(agent, %{visible: ["multiply"]}))

      assert {:ok, %{visible: ["add"]}} =
               Toolset.select(tools, Toolset.narrow_policy(%{hidden: ["multiply"]}, %{hidden: []}))
    end

    @tag obligation: "jido.ai.tools.I3"
    test "keeps a requirement that the Agent sets" do
      assert %{requirement: :required} = Toolset.narrow_policy(%{requirement: :required}, %{requirement: :optional})
      assert %{requirement: :required} = Toolset.narrow_policy(%{requirement: :required}, %{requirement: :disabled})
      assert %{requirement: :disabled} = Toolset.narrow_policy(%{requirement: :disabled}, %{requirement: :required})
      assert %{requirement: :disabled} = Toolset.narrow_policy(%{requirement: :optional}, %{requirement: :disabled})
    end
  end

  @tag obligation: "jido.ai.tools.I3"
  test "an Agent's output_chars is an upper bound for its requests" do
    agent_limits = %{limits: %{output_chars: 100_000}}

    assert %{limits: %{output_chars: 2_000}} =
             RequestPolicy.narrow(%{limits: %{output_chars: 2_000}}, agent_limits, %{
               limits: %{output_chars: 2_000}
             })

    assert %{limits: %{output_chars: 100_000}} =
             RequestPolicy.narrow(%{limits: %{output_chars: 500_000}}, agent_limits, %{
               limits: %{output_chars: 500_000}
             })

    assert %{limits: %{output_chars: 100_000}} =
             RequestPolicy.narrow(%{limits: %{}}, agent_limits, %{})
  end
end
