Code.require_file("job_runtime.ex", __DIR__)
Code.require_file("pending_job_recovery.ex", __DIR__)
Code.require_file("../../support/job_runner.exs", __DIR__)

defmodule Jido.Examples.Runtime.PendingJobRecoveryTest do
  use Jido.Test.Agent.FeatureSDKCase
  @moduletag :integration
  @moduletag :example

  @moduletag group: :runtime

  alias Jido.Examples.PendingJobRecovery, as: Example
  alias Jido.Test.Persistence.ProbeStore
  alias Jido.Examples.PendingJobRecovery.JobRuntime, as: Jobs
  alias Jido.Examples.PendingJobRecovery.JobRuntime.Server, as: JobServer

  setup c do
    store = {ProbeStore, store: start_supervised!(ProbeStore)}
    {:ok, c |> restart_jido!(store) |> Map.put(:store, store)}
  end

  test "saved approval requires an explicit new attempt after runtime loss", c do
    id = unique_id("example-pending-job")
    server = start_example(c, id, false)

    {:ok, route_signal_1} = Example.request_job_signal(%{job_id: "job-1", value: 3})

    (
      assert {:ok, %Jido.AgentServer.TurnResult{} = turn_result} =
               Jido.AgentServer.call(server, route_signal_1, [])

      assert turn_result.status in [:committed, :waiting]
    )

    {:ok, route_signal_2} =
      Example.approve_job_signal(%{job_id: "job-1", attempt_id: "attempt-1"})

    (
      assert {:ok, %Jido.AgentServer.TurnResult{} = turn_result} =
               Jido.AgentServer.call(server, route_signal_2,
                 context: Jido.Test.Examples.JobRunner.portable_context(self())
               )

      assert turn_result.status in [:committed, :waiting]
      approved = Jido.AgentServer.snapshot(server).agent
    )

    assert approved.state.status == :running
    assert_receive {:job_work, first_task, 3}, 1000

    server_ref = Process.monitor(server)
    task_ref = Process.monitor(first_task)
    assert :ok = Jido.stop_agent(c.jido, server)
    assert_receive {:DOWN, ^server_ref, :process, ^server, _reason}, 1000
    assert_receive {:DOWN, ^task_ref, :process, ^first_task, _reason}, 1000
    eventually(fn -> Jido.whereis_agent(c.jido, id) == nil end)

    restored = start_example(c, id, :required)
    assert Jido.AgentServer.snapshot(restored).agent.state.status == :running
    assert Jido.AgentServer.snapshot(restored).agent.state.approved?

    assert JobServer.jobs(
             Jido.Test.AgentServer.ExampleRuntime.plugin(
               Jido.Test.AgentServer.ExampleRuntime.activation(restored),
               Jobs
             )
           ) == []

    {:ok, route_signal_3} = Example.retry_job_signal(%{job_id: "job-1", attempt_id: "attempt-2"})

    (
      assert {:ok, %Jido.AgentServer.TurnResult{} = turn_result} =
               Jido.AgentServer.call(restored, route_signal_3,
                 context: Jido.Test.Examples.JobRunner.portable_context(self())
               )

      assert turn_result.status in [:committed, :waiting]
      retrying = Jido.AgentServer.snapshot(restored).agent
    )

    assert retrying.state.attempts == ["attempt-1", "attempt-2"]
    assert_receive {:job_work, second_task, 3}, 1000

    before_stale = Jido.AgentServer.snapshot(restored)

    {:ok, route_signal_4} =
      Example.settle_attempt_signal(%{
        job_id: "attempt-1",
        status: :completed,
        result: "stale"
      })

    assert {:ok, %Jido.AgentServer.TurnResult{status: :failed, error: _}} =
             Jido.AgentServer.call(restored, route_signal_4, [])

    after_stale = Jido.AgentServer.snapshot(restored)
    assert after_stale.agent == before_stale.agent
    assert after_stale.agent_revision == before_stale.agent_revision
    send(second_task, {:finish, {:ok, "artifact:6"}})
    eventually(fn -> Jido.AgentServer.snapshot(restored).agent.state.status == :completed end)
    assert Jido.AgentServer.snapshot(restored).agent.state.result == "artifact:6"
  end

  defp start_example(c, id, restore) do
    assert {:ok, server} =
             Jido.Test.AgentServer.ExampleRuntime.start_agent(c.jido, Example,
               id: id,
               persistence_mode: if(restore == false, do: :create, else: :restore)
             )

    server
  end
end
