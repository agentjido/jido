defmodule Jido.Cluster.InstanceManagerFailureTest do
  use ExUnit.Case, async: true
  use Covenant.Case, component: "jido.instance", async: true

  import Jido.Test.Eventually

  alias Jido.Cluster.InstanceManager
  alias Jido.Test.ClusterGuest

  @moduletag :tmp_dir
  @moduletag obligation: "jido.instance.I17"

  defp spec(c, name, opts) do
    [
      name: Module.concat(__MODULE__, name),
      namespace: "test/keyed/failure",
      keys: ["guest"],
      members: [node()],
      store: {Jido.Persistence.File, path: c.tmp_dir}
    ] ++ opts
  end

  test "failure options are validated and only an opted-in authority tells participants to stop", c do
    Process.flag(:trap_exit, true)
    assert {:error, {:invalid_option, :standby}} = InstanceManager.start_link(spec(c, BadStandby, standby: 2))

    assert {:error, {:invalid_option, :on_authority_loss}} =
             InstanceManager.start_link(spec(c, BadLoss, on_authority_loss: :freeze))

    plain = start_supervised!({InstanceManager, spec(c, Plain, [])}, id: :plain)
    assert [mesh: ^plain] = InstanceManager.options(plain)[:cluster]
    stopping = start_supervised!({InstanceManager, spec(c, Stopping, on_authority_loss: :stop)}, id: :stopping)
    assert [mesh: ^stopping, on_authority_loss: :stop] = InstanceManager.options(stopping)[:cluster]
  end

  test "a participant stops its activations when its authority goes away", c do
    opts = spec(c, Watched, on_authority_loss: :stop)
    manager = start_supervised!({InstanceManager, opts}, id: :manager)
    start_supervised!({Jido, InstanceManager.options(manager)}, id: :jido)
    assert {:ok, address} = InstanceManager.create(manager, "guest", ClusterGuest)
    assert {:ok, %{agent_revision: 1}} = InstanceManager.call(manager, "guest", visit())
    assert {:ok, pid} = Jido.resolve_agent(opts[:name], address)
    :ok = stop_supervised(:manager)
    eventually(fn -> not Process.alive?(pid) end)
    assert {:error, :not_found} = Jido.resolve_agent(opts[:name], address)
  end

  test "a participant without the option keeps its activations when the authority goes away", c do
    opts = spec(c, Unwatched, [])
    manager = start_supervised!({InstanceManager, opts}, id: :manager)
    start_supervised!({Jido, InstanceManager.options(manager)}, id: :jido)
    assert {:ok, address} = InstanceManager.create(manager, "guest", ClusterGuest)
    assert {:ok, pid} = InstanceManager.get(manager, "guest")
    :ok = stop_supervised(:manager)
    Process.sleep(200)
    assert Process.alive?(pid)
    assert {:ok, ^pid} = Jido.resolve_agent(opts[:name], address)
  end

  defp visit, do: Jido.Signal.new!("park.visit", %{}, source: "/gate")
end
