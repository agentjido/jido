defmodule Jido.Instance.MeshTest do
  use ExUnit.Case, async: true
  use Covenant.Case, component: "jido.instance", async: true

  alias Jido.Agent.Address
  alias Jido.Instance.Mesh
  alias Jido.Persistence.{ETS, Store}
  @moduletag obligation: "jido.instance.I13"
  @host __MODULE__.Host

  test "automatic placement requires an explicit mode and connected members" do
    address = Address.new!(namespace: "test/mesh/connect", id: "1")
    opts = [instance: @host, addresses: [address], members: [:missing@localhost], store: {ETS, table: __MODULE__}]
    assert {:error, {:invalid_failover, _}} = start_supervised({Mesh, [failover: :unknown] ++ opts})
    assert {:error, {:cluster_unavailable, _}} = start_supervised({Mesh, [failover: :automatic] ++ opts})
  end

  test "rendezvous ranking depends on the set and moves only keys won by a joining node" do
    for key <- 1..100 do
      old = Mesh.rank(:manager, key, [:a, :b, :c])
      assert old == Mesh.rank(:manager, key, [:c, :b, :a, :b])
      assert old == List.delete(Mesh.rank(:manager, key, [:d, :c, :a, :b]), :d)
    end
  end

  test "a failed move leaves the version, activation grant and record intact" do
    namespace = "test/mesh/failure"
    addr = Address.new!(namespace: namespace, partition: "west", id: "1")

    mesh =
      start_supervised!({Mesh, instance: @host, members: [node()], addresses: [addr], store: {ETS, table: __MODULE__}})

    opts = Mesh.options(mesh)
    key = Jido.Persistence.agent_key(addr)
    store = opts[:persistence]
    assert {:ok, _, 1} = Mesh.owner(mesh, addr)
    assert {:error, :not_found} = Mesh.owner(mesh, %{addr | partition: "east"})
    assert :ok = Store.compare_and_swap(store, key, :not_found, "one")
    assert {:ok, "one", condition} = Store.read(store, key)
    assert {:error, :invalid_members} = Mesh.reconfigure(mesh, 1, [])
    assert {:error, :conflict} = Mesh.reconfigure(mesh, 2, [node()])
    assert {:error, :cluster_unavailable} = Mesh.reconfigure(mesh, 1, [:missing@localhost])
    assert {:ok, 1, [_]} = Mesh.topology(mesh)
    assert {:ok, "one", ^condition} = Store.read(store, key)
    assert :ok = Store.compare_and_swap(store, key, condition, "two")
    assert {:error, :conflict} = Store.compare_and_swap(store, key, condition, "stale")
    assert {:error, {:rejected, :cluster_not_home}} = Store.delete(store, Jido.Persistence.agent_key(%{addr | id: "2"}))
    assert {:error, :cluster_not_home} = Mesh.admitted(mesh, addr, 2, fn -> flunk("stale request ran") end)
    assert :ok = GenServer.stop(mesh)
    assert {:error, :cluster_unavailable} = Mesh.owner(mesh, addr)
    assert {:error, :cluster_unavailable} = Store.read(store, key)
  end

  test "a move cannot publish before every old owner confirms the stop" do
    addr = Address.new!(namespace: "test/mesh/admit", id: "1")

    mesh =
      start_supervised!({Mesh, instance: @host, members: [node()], addresses: [addr], store: {ETS, table: __MODULE__}})

    ref = make_ref()
    assert {:ok, @host, _} = Mesh.request(mesh, {:prepare, ref, 1, [:other@host]})
    assert {:error, :cluster_busy} = Mesh.owner(mesh, addr)
    assert {:error, :conflict} = Mesh.request(mesh, {:publish, ref})
    assert :ok = Mesh.request(mesh, {:abort, ref})
    assert {:ok, _, 1} = Mesh.owner(mesh, addr)
  end

  test "draining an Address blocks execution writes and deletes but preserves checkpoint reads" do
    address = Address.new!(namespace: "test/mesh/records", partition: "west", id: "1")

    mesh =
      start_supervised!(
        {Mesh, instance: @host, members: [node()], addresses: [address], store: {ETS, table: __MODULE__}}
      )

    store = Mesh.options(mesh)[:persistence]
    id = {:jido_execution, address.namespace, address.partition, address.id, "turn"}
    key = "jido:execution:v3:" <> Base.url_encode64(:erlang.term_to_binary(id), padding: false)
    batch = key <> ":batches:1"
    assert :ok = Store.compare_and_swap(store, batch, :not_found, "saved")
    assert {:ok, "saved", condition} = Store.read(store, batch)

    ref = make_ref()
    assert {:ok, @host, _} = Mesh.request(mesh, {:prepare, ref, 1, [:other@host]})
    assert {:ok, "saved", ^condition} = Store.read(store, batch)
    denied = {:error, {:rejected, :cluster_not_home}}
    assert ^denied = Store.compare_and_swap(store, key, :not_found, "new")
    assert ^denied = Store.compare_and_swap(store, batch, condition, "changed")
    assert ^denied = Store.delete(store, batch)

    assert :ok = Mesh.request(mesh, {:abort, ref})
    assert {:error, :not_found} = Store.read(store, key)
    assert {:ok, "saved", ^condition} = Store.read(store, batch)
    assert :ok = Store.delete(store, batch)
  end
end
