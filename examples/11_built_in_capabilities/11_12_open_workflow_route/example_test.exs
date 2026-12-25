Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.OpenWorkflow.TriageTest do
  use Jido.Test.Case, async: false

  alias Jido.{AgentServer, Exec, OpenWorkflow, Signal}
  alias Jido.Examples.OpenWorkflow.Triage
  alias Triage.{Escalate, Workflow}

  @moduletag :integration
  @moduletag :example
  @fixture Path.join(__DIR__, "fixtures/triage.yaml")

  test "the same imported Flow runs directly and on an Agent route", %{jido: jido} do
    assert {:ok, flow} = OpenWorkflow.from_yaml(File.read!(@fixture), calls: %{"escalate" => Escalate})
    assert flow == Workflow.flow()

    assert {:ok, agent} = Jido.start_agent(jido, Triage, id: unique_id("ticket-triage"))
    assert :ok = AgentServer.await_ready(agent)

    for {level, queue} <- [{"urgent", "urgent"}, {"routine", "standard"}] do
      input = %{"id" => "ticket-42", "severity" => level}
      expected = %{"id" => "ticket-42", "queue" => queue}
      assert {:ok, ^expected} = Exec.run(flow, input)

      signal = Signal.new!("examples.ows.triage.requested", input, source: "/examples/ows")
      assert {:ok, %{status: :committed, reply: reply}} = AgentServer.call(agent, signal)
      assert reply.type == "examples.ows.triage.completed"
      assert reply.data == expected
    end

    assert :ok = Jido.stop_agent(jido, agent)
  end

  test "an unknown call fails at import" do
    assert {:error, error} = OpenWorkflow.from_yaml(File.read!(@fixture))
    assert error.details.ows_reason == :unsupported_feature
    assert error.details.path == ["do", 1, "escalateTicket", "call"]
  end
end
