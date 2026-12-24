defmodule Jido.Cluster.InstanceManagerDynamicTest do
  use ExUnit.Case, async: true
  use Covenant.Case, component: "jido.instance", async: true

  alias Jido.Agent.Address
  alias Jido.Cluster.InstanceManager
  alias Jido.Test.ClusterGuest

  @moduletag :tmp_dir
  @moduletag obligation: "jido.instance.I16"

  def ticket_id({:ticket, n}) when is_integer(n), do: "ticket-#{n}"
  def ticket_id({:alias, n}) when is_integer(n), do: "ticket-#{n}"
  def ticket_id(_), do: nil

  defp start_park(c, name, generation, opts \\ []) do
    instance = Module.concat(__MODULE__, name)
    store = {Jido.Persistence.File, path: c.tmp_dir}
    spec = [name: instance, namespace: "test/keyed/dyn", members: [node()], store: store] ++ opts
    spec = Keyword.put_new(spec, :keys, :dynamic)
    manager = start_supervised!({InstanceManager, spec}, id: {:manager, generation})
    start_supervised!({Jido, InstanceManager.options(manager)}, id: {:jido, generation})
    instance
  end

  defp stop_park(generation) do
    :ok = stop_supervised({:jido, generation})
    :ok = stop_supervised({:manager, generation})
  end

  defp visit, do: Jido.Signal.new!("park.visit", %{}, source: "/gate")

  test "create admits new keys and a new authority recovers them from the Store", c do
    name = start_park(c, Recover, 1)
    assert {:error, :not_found} = InstanceManager.owner_node(name, "a")
    assert {:error, :not_found} = InstanceManager.call(name, "a", visit())
    assert {:ok, %Address{id: "a"}} = InstanceManager.create(name, "a", ClusterGuest)
    assert {:ok, _} = InstanceManager.create(name, "b", ClusterGuest)
    assert {:error, _} = InstanceManager.create(name, "a", ClusterGuest)
    assert {:ok, %{agent_revision: 1}} = InstanceManager.call(name, "a", visit())
    assert {:ok, %{addresses: 2, version: 1}} = InstanceManager.stats(name)
    stop_park(1)

    assert {:error, :cluster_unavailable} = InstanceManager.owner_node(name, "a")
    ^name = start_park(c, Recover, 2)
    assert {:ok, %{addresses: 2}} = InstanceManager.stats(name)
    assert InstanceManager.owner_node(name, "b") == node()
    assert {:ok, %{agent_revision: 2}} = InstanceManager.call(name, "a", visit())
    assert {:error, :not_found} = InstanceManager.owner_node(name, "c")
  end

  test "a key encoder maps application terms to stable IDs and rejects collisions", c do
    name = start_park(c, Encoded, 1, key_id: {__MODULE__, :ticket_id})
    assert {:ok, %Address{id: "ticket-7"}} = InstanceManager.create(name, {:ticket, 7}, ClusterGuest)
    assert {:ok, %{agent_revision: 1}} = InstanceManager.call(name, {:ticket, 7}, visit())
    assert {:error, _} = InstanceManager.create(name, {:alias, 7}, ClusterGuest)
    assert {:ok, %{agent_revision: 2}} = InstanceManager.call(name, {:alias, 7}, visit())
    assert {:error, :invalid_key} = InstanceManager.create(name, "plain", ClusterGuest)
    assert {:error, :invalid_key} = InstanceManager.owner_node(name, :other)
  end

  test "a fixed catalogue still rejects unknown keys and invalid encoders fail at start", c do
    name = start_park(c, Fixed, 1, keys: ["known"])
    assert {:error, :not_found} = InstanceManager.create(name, "unknown", ClusterGuest)
    assert {:ok, _} = InstanceManager.create(name, "known", ClusterGuest)
    store = {Jido.Persistence.File, path: c.tmp_dir}

    assert {:error, :invalid_key} =
             InstanceManager.start_link(
               name: __MODULE__.BadKeys,
               namespace: "test/keyed/bad",
               keys: [:atom_key],
               members: [node()],
               store: store
             )
  end
end
