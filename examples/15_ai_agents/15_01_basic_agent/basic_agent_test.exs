Code.require_file("../../support/offline_inference_client.ex", __DIR__)
Code.require_file("agent.ex", __DIR__)

defmodule Jido.Examples.AI.BasicAgentTest do
  use ExUnit.Case, async: true

  @moduletag :integration
  @moduletag :example

  alias Jido.Examples.AI.BasicAgent.Agent, as: Example
  alias Jido.Examples.Support.OfflineInferenceClient

  test "the Agent stores current reasoning defaults" do
    assert %{defaults: defaults, tools: []} = Example.explain()
    assert defaults.model == "openai:gpt-4o-mini"
    assert defaults.instructions == "Reply in one short sentence."
  end

  test "one offline model result returns a correlated reply" do
    agent = Example.instantiate!(id: "basic-ai")

    request =
      Example.request_signal!(%{
        input: "What is OTP?",
        options: %{offline_response: "OTP is a runtime for reliable systems."}
      })

    # Keep the client in execution context. The Agent definition only selects the model.
    context = %{jido_ai_inference_client: OfflineInferenceClient}

    assert {:ok, next, [%Jido.Agent.Directive.Reply{signal: reply}]} =
             Example.cmd(agent, request, context: context)

    assert agent.state.session == nil
    assert reply.data.status == :completed
    assert reply.data.output == "OTP is a runtime for reliable systems."
    assert next.state.session.thread.rev > 0
    assert reply.source == Example.definition().signal_source
  end
end
