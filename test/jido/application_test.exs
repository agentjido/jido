defmodule Jido.ApplicationTest do
  use Covenant.Case, component: "jido.application", async: false

  alias Jido.Instance.Names

  @resident_children [
    Jido.Signal.Registry,
    Jido.Blackboard.Registry,
    Jido.Exec.TaskSupervisor,
    Jido.Telemetry.AI.CorrelationStore,
    Jido.Instance.NamespaceRegistry,
    Jido.Persistence.ETS.Owner,
    Names.exec_runner(nil)
  ]

  @expected_telemetry_handlers [
    "jido-semantic-logger",
    "jido-ai-runtime-telemetry",
    "jido-ai-semantic-logger"
  ]

  @tag obligation: "jido.application.I1"
  test "starts the single :jido OTP supervisor with its required core children" do
    assert Application.spec(:jido, :mod) == {Jido.Application, []}

    supervisor = Process.whereis(Jido.Supervisor)
    assert is_pid(supervisor)
    assert Process.alive?(supervisor)

    children = Supervisor.which_children(supervisor)
    child_pids = for {_id, pid, _type, _modules} <- children, is_pid(pid), do: pid

    assert Supervisor.count_children(supervisor).active >= length(@resident_children)

    for name <- @resident_children do
      pid = Process.whereis(name)
      assert is_pid(pid)
      assert Process.alive?(pid)
      assert pid in child_pids
    end

    assert Jido.Catalog.Discovery.ready?() or
             Enum.any?(children, fn {id, _pid, _type, _modules} -> id == Jido.Catalog.Discovery end)
  end

  @tag obligation: "jido.application.I2"
  test "attaches default Jido and AI telemetry handlers at startup" do
    attached_ids =
      []
      |> :telemetry.list_handlers()
      |> Enum.map(& &1.id)
      |> MapSet.new()

    for handler_id <- @expected_telemetry_handlers do
      assert MapSet.member?(attached_ids, handler_id)
    end
  end
end
