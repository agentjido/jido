defmodule Jido.PublicAPITest do
  use Jido.Test.Case, async: true

  test "builds instance supervisor names" do
    assert Jido.Instance.Names.agent_supervisor(MyApp.Jido) == MyApp.Jido.AgentSupervisor
    assert Jido.Instance.Names.agent_supervisor(MyApp.Sub.Jido) == MyApp.Sub.Jido.AgentSupervisor
  end

  test "generates unique UUID7 identifiers" do
    id1 = Jido.Id.uuid7()
    id2 = Jido.Id.uuid7()

    assert Jido.Id.uuid7?(id1)
    assert Jido.Id.uuid7?(id2)
    refute id1 == id2
  end

  test "ID lookup is local and Address operations keep their AgentServer result shapes", %{jido: instance} do
    assert {:ok, address} = Jido.agent_address(instance, "worker")
    assert is_nil(Jido.whereis_agent(instance, address.id))
    assert {:error, :not_found} = Jido.resolve_agent(instance, address)

    assert {:ok, pid} = Jido.start_agent(instance, Jido.Test.AgentServer.RuntimeFixtures.RuntimeAgent, id: address.id)
    assert :ok = Jido.AgentServer.await_ready(pid)
    assert ^pid = Jido.whereis_agent(instance, address.id)
    assert {:ok, ^pid} = Jido.resolve_agent(instance, address)
    assert %Jido.AgentServer.Status{} = Jido.status(instance, address)
    assert {:ok, nil} = Jido.agent_ownership(instance, address)

    signal = signal("cron.tick")
    assert %Jido.AgentServer.Pending{} = pending = Jido.submit(instance, address, signal)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = Jido.AgentServer.await(pending)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = Jido.call(instance, address, signal)
  end

  test "stop_agent/3 returns not_found for an unknown id", %{jido: jido} do
    assert {:error, :not_found} = Jido.stop_agent(jido, "missing-agent")
  end

  test "thaw/4 rejects a malformed Agent id or option list", %{jido: jido} do
    assert {:error, %Jido.Error.ValidationError{details: %{operation: :thaw, id: :agent}}} =
             Jido.thaw(jido, Jido.Agent, :agent)

    assert {:error, %Jido.Error.ValidationError{details: %{operation: :thaw, opts: :bad}}} =
             Jido.thaw(jido, Jido.Agent, "agent-1", :bad)
  end

  test "stop_agent/3 returns timeout when the server does not answer", %{jido: jido} do
    silent = spawn_link(fn -> Process.sleep(:infinity) end)

    assert {:error, :timeout} = Jido.stop_agent(jido, silent)
    assert Process.alive?(silent)
  end
end
