defmodule Jido.ApplicationTest do
  use Covenant.Case, component: "jido.application", async: false

  import Jido.Test.Eventually

  alias Jido.Signal.Bus

  defmodule Echo do
    use Jido.Action, name: "startup_echo"

    @impl true
    def run(params, _context), do: {:ok, params}
  end

  defmodule Agent do
    use Jido.Agent, name: "startup_agent"

    state do
      schema Jido.Joi.object(%{count: Jido.Joi.integer() |> Jido.Joi.default(0)})
    end

    routes do
      route "startup.ready" do
        action _input, context: context do
          {:ok, %{count: context.agent_state.count + 1}}
        end
      end
    end
  end

  @tag obligation: ["jido.application.I1", "jido.application.I2"]
  test "starts only the shared services and supports core operations" do
    assert Application.spec(:jido, :mod) == {Jido.Application, []}
    root = Process.whereis(Jido.Supervisor)

    assert_eventually(Jido.Catalog.Discovery.ready?() and Supervisor.count_children(root).active == 2,
      timeout: 12_000
    )

    children = Supervisor.which_children(root)
    assert Enum.sort(for {id, _, _, _} <- children, do: id) == [Jido.Exec.TaskSupervisor, Jido.GlobalRegistry]
    assert Enum.any?(:telemetry.list_handlers([]), &(&1.id == "jido-semantic-logger"))

    assert {:ok, %{test: true}} = Jido.Exec.run(Echo, %{test: true})
    bus = start_supervised!({Bus, name: "startup-bus"})
    assert {:ok, ^bus} = Bus.whereis("startup-bus")
    assert {:ok, _subscription} = Bus.subscribe(bus, "startup.*")
    signal = Jido.Signal.new!("startup.ready", %{}, source: "/test/startup")
    assert {:ok, [_]} = Bus.publish(bus, [signal])
    assert_receive {:signal, ^signal}

    start_supervised!({Jido, name: Jido, namespace: "test/startup"})
    assert {:ok, %{namespace: "test/startup"}} = Jido.agent_address(Jido, "worker")
    assert {:ok, worker} = Jido.start_agent(Jido, Agent, id: "worker")
    assert :ok = Jido.AgentServer.await_ready(worker)
    assert {:ok, %{status: :committed}} = Jido.AgentServer.call(worker, signal)
    assert %{agent: %{state: %{count: 1}}} = Jido.AgentServer.snapshot(worker)
  end

  @tag obligation: "jido.application.I3"
  test "a host-owned Runner supports a standalone AgentServer" do
    runner = __MODULE__.Runner
    worker = __MODULE__.Standalone
    agent = Jido.Agent.instantiate!(Agent, id: "standalone")

    assert {:error, {%Jido.Error.ValidationError{message: "expected a named Runic Runner in :runner"}, _child}} =
             start_supervised({Jido.AgentServer, agent: agent, name: worker})

    start_supervised!({Runic.Runner, name: runner, store: Jido.Persistence.ContinuationStore})
    start_supervised!({Jido.AgentServer, agent: agent, runner: runner, name: worker})

    assert :ok = Jido.AgentServer.await_ready(worker)
    signal = Jido.Signal.new!("startup.ready", %{}, source: "/test/startup")
    assert {:ok, %{status: :committed}} = Jido.AgentServer.call(worker, signal)
    assert %{agent: %{state: %{count: 1}}} = Jido.AgentServer.snapshot(worker)
  end

  @tag obligation: "jido.application.I1"
  test "restarts the shared Registry and its Bus without replacing the Exec TaskSupervisor" do
    bus = start_supervised!({Bus, name: "restart-bus"})
    registry = Process.whereis(Jido.GlobalRegistry)
    root = Process.whereis(Jido.Supervisor)
    exec = Process.whereis(Jido.Exec.TaskSupervisor)
    ref = Process.monitor(registry)
    bus_ref = Process.monitor(bus)
    lifecycle = Jido.AgentServer.Lifecycle
    assert :ok = lifecycle.record_start_failure(:not_found, [bus])

    assert :ok = :sys.suspend(root)

    try do
      Process.exit(registry, :kill)
      assert_receive {:DOWN, ^ref, :process, ^registry, :killed}
      assert_receive {:DOWN, ^bus_ref, :process, ^bus, :killed}
    after
      assert :ok = :sys.resume(root)
    end

    assert_eventually(match?({:ok, pid} when pid != bus, Bus.whereis("restart-bus")), timeout: 2_000)
    assert Process.whereis(Jido.Exec.TaskSupervisor) == exec
    assert {:error, :not_found} = Jido.AgentServer.await_ready(bus)
  end
end
