Code.require_file("approval.ex", __DIR__)

defmodule Jido.Examples.GeneratedApprovalTest do
  use ExUnit.Case, async: false
  @moduletag :integration
  @moduletag :example

  alias Jido.AgentServer, as: Server
  alias Jido.Examples.GeneratedApproval.{Release, Review}

  test "a typed Directive needs a revision and a timeout consumes it only once" do
    assert {:error, _} = Review.validate(%Review{id: ""})
    agent = Release.instantiate!(id: "local-review")
    assert {:ok, pending, [%Review{id: "v2"}]} = Release.cmd(agent, Release.start_signal!(%{id: "v2"}))
    timeout = Release.timeout_signal!(%{id: "v2"})
    assert {:ok, finished, []} = Release.cmd(pending, timeout)
    assert finished.state.outcome == "expired"
    assert {:error, _} = Release.cmd(finished, timeout)
  end

  test "restoration preserves a pending revision and only one competing decision commits" do
    Process.register(self(), __MODULE__)
    id = System.unique_integer([:positive])
    instance = :"review_#{id}"

    start_supervised!(
      {Jido, name: instance, namespace: "examples/review/#{id}", persistence: {Jido.Persistence.ETS, table: instance}}
    )

    {:ok, address} = Jido.agent_address(instance, "release")
    {:ok, server} = Jido.start_agent(instance, Release, id: address.id)
    :ok = Server.await_ready(server)
    signal = Release.start_signal!(%{id: "release-v2"})

    assert {:ok, %{status: :committed}} =
             Server.call(server, signal, context: %{reviewer: {:named, target: {:name, __MODULE__}}})

    assert_receive {:signal, %Jido.Signal{type: "review.pending", data: %{id: "release-v2"}}}, 1_000
    assert :ok = Jido.stop_agent(instance, server)
    assert {:ok, restored} = Jido.activate_agent(instance, address)
    assert :ok = Server.await_ready(restored)
    assert restored != server
    assert %{agent: %{state: %{pending: "release-v2"}}, agent_revision: 1} = Server.snapshot(restored)
    assert {:ok, %{status: :failed}} = Server.call(restored, decision("release-v1", "approved"))

    owner = self()

    tasks =
      for result <- ["approved", "rejected"] do
        Task.async(fn ->
          send(owner, {:ready, self()})
          assert_receive :decide, 2_000
          {:ok, turn} = Server.call(restored, decision("release-v2", result))
          {turn.status, result}
        end)
      end

    for %Task{pid: pid} <- tasks, do: assert_receive({:ready, ^pid}, 1_000)
    for task <- tasks, do: send(task.pid, :decide)
    assert [committed: winner, failed: _] = tasks |> Task.await_many() |> Enum.sort()
    assert {:ok, %{status: :failed}} = Server.call(restored, decision("release-v2", winner))
    assert %{agent: %{state: %{outcome: ^winner, pending: nil}}, agent_revision: 2} = Server.snapshot(restored)
    refute_received {:signal, %Jido.Signal{type: "review.pending"}}
    assert :ok = Jido.stop_agent(instance, restored)
    assert Jido.resident_agent_count(instance) == 0
  end

  defp decision(id, value), do: Release.resume_signal!(%{id: id, decision: value})
end
