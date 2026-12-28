defmodule Jido.Cluster.InstanceManagerDynamicTest do
  use Covenant.Case, component: "jido.instance", async: true

  alias Jido.Agent.Address
  alias Jido.Cluster.InstanceManager
  alias Jido.Persistence.ETS
  alias Jido.Test.ClusterGuest

  @moduletag :tmp_dir
  @moduletag obligation: "jido.instance.I16"

  def ticket_id({:ticket, n}) when is_integer(n), do: "ticket-#{n}"
  def ticket_id({:alias, n}) when is_integer(n), do: "ticket-#{n}"
  def ticket_id(:broken), do: raise(ArgumentError, "cannot encode")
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

  test "create admits new keys and a new authority recovers them from the Store", c do
    name = start_park(c, Recover, 1)
    assert {:error, :not_found} = InstanceManager.owner_node(name, "a")
    assert {:error, :not_found} = InstanceManager.call(name, "a", ClusterGuest.visit())
    assert {:ok, %Address{id: "a"}} = InstanceManager.create(name, "a", ClusterGuest)
    assert {:ok, _} = InstanceManager.create(name, "b", ClusterGuest)
    assert {:error, _} = InstanceManager.create(name, "a", ClusterGuest)
    assert {:ok, %{agent_revision: 1}} = InstanceManager.call(name, "a", ClusterGuest.visit())
    assert {:ok, %{addresses: 2, version: 1}} = InstanceManager.stats(name)
    stop_park(1)

    assert {:error, :cluster_unavailable} = InstanceManager.owner_node(name, "a")
    ^name = start_park(c, Recover, 2)
    assert {:ok, %{addresses: 2}} = InstanceManager.stats(name)
    assert InstanceManager.owner_node(name, "b") == node()
    assert {:ok, %{agent_revision: 2}} = InstanceManager.call(name, "a", ClusterGuest.visit())
    assert {:error, :not_found} = InstanceManager.owner_node(name, "c")
  end

  test "catalogue recovery crosses page boundaries and ignores unrelated and malformed keys" do
    namespace = "test/recovery/#{System.unique_integer([:positive])}"
    opts = [table: __MODULE__]
    address = Address.new!(namespace: namespace, id: "unknown")

    for i <- 1..501 do
      key = Jido.Persistence.agent_key(%{address | id: to_string(i)})
      :ok = ETS.put(key, "record", opts)
    end

    :ok = ETS.put(Jido.Persistence.agent_key(%{address | namespace: "other"}), "record", opts)
    :ok = ETS.put("jido:agent:v3:!", "bad key", opts)
    tuple = :erlang.term_to_binary({namespace, nil, address.id})

    for bytes <- [:erlang.term_to_binary(address), tuple <> "trailing"] do
      :ok = ETS.put("jido:agent:v3:" <> Base.url_encode64(bytes, padding: false), "malformed", opts)
    end

    spec = [name: __MODULE__.Pages, namespace: namespace, keys: :dynamic, members: [node()], store: {ETS, opts}]
    manager = start_supervised!({InstanceManager, spec})
    assert {:ok, %{addresses: 501}} = InstanceManager.stats(manager)
    assert {:error, :not_found} = InstanceManager.owner_node(manager, "unknown")
    for key <- ["1", "501"], do: assert(InstanceManager.owner_node(manager, key) == node())
  end

  test "a key encoder maps application terms to stable IDs and rejects collisions", c do
    name = start_park(c, Encoded, 1, key_id: {__MODULE__, :ticket_id})
    assert {:ok, %Address{id: "ticket-7"}} = InstanceManager.create(name, {:ticket, 7}, ClusterGuest)
    assert {:ok, %{agent_revision: 1}} = InstanceManager.call(name, {:ticket, 7}, ClusterGuest.visit())
    assert {:error, _} = InstanceManager.create(name, {:alias, 7}, ClusterGuest)
    assert {:ok, %{agent_revision: 2}} = InstanceManager.call(name, {:alias, 7}, ClusterGuest.visit())

    for invalid <- ["plain", :other, :broken] do
      assert {:error, :invalid_key} = InstanceManager.owner_node(name, invalid)
      assert {:error, :invalid_key} = InstanceManager.create(name, invalid, ClusterGuest)
    end

    assert {:ok, %{addresses: 1}} = InstanceManager.stats(name)
  end

  test "a fixed catalogue still rejects unknown keys and invalid encoders fail at start", c do
    name = start_park(c, Fixed, 1, keys: ["known"])
    assert {:error, :not_found} = InstanceManager.create(name, "unknown", ClusterGuest)
    assert {:ok, _} = InstanceManager.create(name, "known", ClusterGuest)
    store = {Jido.Persistence.File, path: c.tmp_dir}

    options = [name: __MODULE__.BadKeys, namespace: "test/keyed/bad", members: [node()], store: store]

    for keys <- [[:atom_key], [""], ["good" | :bad], :invalid] do
      assert {:error, :invalid_key} = InstanceManager.start_link([keys: keys] ++ options)
    end

    assert {:error, :invalid_key} =
             InstanceManager.start_link([keys: [:broken], key_id: {__MODULE__, :ticket_id}] ++ options)
  end
end
