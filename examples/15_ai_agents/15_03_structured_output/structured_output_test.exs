Code.require_file("agent.ex", __DIR__)

defmodule Jido.Examples.AI.StructuredOutputTest do
  use Jido.Test.Case, async: false
  import Mimic

  @moduletag :integration
  @moduletag :example

  setup :set_mimic_global
  setup :verify_on_exit!

  alias Jido.Examples.AI.StructuredOutput.Agent
  alias Jido.Test.Examples.AIModel

  test "preflight carries the strict output schema" do
    assert {:ok, %{params: %{output_schema: schema}}} = Agent.preflight(%{input: "Assess OTP"})
    assert schema == Agent.answer_schema()
    assert schema["additionalProperties"] == false
    assert Enum.sort(schema["required"]) == ["answer", "confidence"]
    assert {:error, _} = ReqLLM.Schema.validate(%{"answer" => "yes"}, schema)
    assert {:error, _} = ReqLLM.Schema.validate(%{"answer" => "yes", "confidence" => 2}, schema)
  end

  defmodule LiteralDefaults do
    use Jido.AI.Agent, name: "literal_output_example"

    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        model "offline:review"

        output_schema(%{
          "type" => "object",
          "required" => ["ready"],
          "properties" => %{"ready" => %{"type" => "boolean"}},
          "additionalProperties" => false
        })
      end
    end
  end

  test "a literal default can override another Agent's schema for one request" do
    assert {:ok, %{params: %{output_schema: override}}} = LiteralDefaults.preflight(%{input: "Check"})
    assert override["required"] == ["ready"]
    assert override["properties"]["ready"]["type"] == "boolean"
    assert override["additionalProperties"] == false
    params = %{input: "Assess OTP", output_schema: override, limits: %{retries: 0}}
    assert {:ok, %{params: %{output_schema: ^override}}} = Agent.preflight(params)

    for {object, status} <- [
          {%{"ready" => false}, :completed},
          {%{"answer" => "OK", "confidence" => 1}, :blocked}
        ] do
      expect(ReqLLM, :generate_text, fn model, context, options ->
        assert options[:output].schema == override
        assert options[:output_validation] == :strict
        {:ok, AIModel.text_response(model, context, JSON.encode!(object), "override", object)}
      end)

      agent = Agent.instantiate!(id: unique_id("override"))
      assert {:ok, _, [%Jido.Agent.Directive.Reply{signal: reply}]} = Agent.cmd(agent, Agent.request_signal!(params))
      assert reply.data.status == status
      if status == :completed, do: assert(reply.data.output == object)
    end

    assert {:ok, %{params: %{output_schema: schema}}} = Agent.preflight(%{input: "Assess OTP"})
    assert schema == Agent.answer_schema()
  end

  test "a client cannot bypass the schema by returning an extra field" do
    object = %{"answer" => "OK", "confidence" => 1, "extra" => true}

    expect(ReqLLM, :generate_text, fn model, context, _ ->
      {:ok, AIModel.text_response(model, context, JSON.encode!(object), "invalid", object)}
    end)

    agent = Agent.instantiate!(id: unique_id("strict-ai"))
    request = Agent.request_signal!(%{input: "Assess OTP", limits: %{retries: 0}})
    assert {:ok, _, [%Jido.Agent.Directive.Reply{signal: reply}]} = Agent.cmd(agent, request)
    assert reply.data.status == :blocked
    refute reply.data[:output] == object
  end

  test "custom clients can return an atom-keyed object" do
    object = %{answer: "OK", confidence: 1}

    expect(ReqLLM, :generate_text, fn model, context, _ ->
      {:ok, AIModel.text_response(model, context, JSON.encode!(object), "custom", object)}
    end)

    agent = Agent.instantiate!(id: unique_id("custom-ai"))
    request = Agent.request_signal!(%{input: "Assess OTP", limits: %{retries: 0}})
    assert {:ok, _, [%Jido.Agent.Directive.Reply{signal: reply}]} = Agent.cmd(agent, request)
    assert reply.data.status == :completed
    assert reply.data.output == object
  end

  test "the structured model object is the completed output" do
    object = %{"answer" => "OTP isolates failure.", "confidence" => 0.95}

    expect(ReqLLM, :generate_text, fn model, context, options ->
      assert options[:output].schema == Agent.answer_schema()
      assert options[:output_validation] == :strict
      {:ok, AIModel.text_response(model, context, JSON.encode!(object), "structured", object)}
    end)

    agent = Agent.instantiate!(id: unique_id("structured-ai"))

    assert {:ok, _next, [%Jido.Agent.Directive.Reply{signal: reply}]} =
             Agent.cmd(agent, Agent.request_signal!(%{input: "Assess OTP"}))

    assert reply.data.output == object
    assert reply.data.status == :completed
  end
end
