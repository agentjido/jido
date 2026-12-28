defmodule Jido.Instance.MeshTest do
  use Covenant.Case, component: "jido.instance", async: true

  alias Jido.Agent.Address
  alias Jido.Instance.Mesh
  alias Jido.Persistence.{ETS, Store}
  @moduletag obligation: "jido.instance.I13"
  @host __MODULE__.Host

  defp start_mesh(opts) do
    defaults = [instance: @host, members: [node()], store: {ETS, table: __MODULE__}]
    start_supervised!({Mesh, defaults ++ opts})
  end

  defp fixed(partition) do
    ns = "test/mesh/#{System.unique_integer([:positive])}"
    address = Address.new!(namespace: ns, partition: partition, id: "1")
    {start_mesh(addresses: [address]), address}
  end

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
    {mesh, addr} = fixed("west")
    key = Jido.Persistence.agent_key(addr)
    store = Mesh.options(mesh)[:persistence]
    assert {:ok, _, 1} = Mesh.owner(mesh, addr)
    assert {:error, :not_found} = Mesh.owner(mesh, %{addr | partition: "east"})
    assert :ok = Store.compare_and_swap(store, key, :not_found, "one")
    assert {:ok, "one", condition} = Store.read(store, key)

    for invalid <- [[], [nil], [true], [node(), node()], [node() | :bad], ["wrong"]] do
      assert {:error, :invalid_members} = Mesh.reconfigure(mesh, 1, invalid)
    end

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
    {mesh, addr} = fixed(nil)
    ref = make_ref()
    assert {:ok, @host, _} = Mesh.request(mesh, {:prepare, ref, 1, [:other@host]})
    assert {:error, :cluster_busy} = Mesh.owner(mesh, addr)
    assert {:error, :conflict} = Mesh.request(mesh, {:publish, ref})
    assert :ok = Mesh.request(mesh, {:abort, ref})
    assert {:ok, _, 1} = Mesh.owner(mesh, addr)
  end

  @tag obligation: ["jido.instance.I13", "jido.instance.I16"]
  test "a planned move freezes registration and advances only the keys that move" do
    namespace = "test/mesh/dynamic"
    here = node()
    members = [:other@host, here]

    mesh = start_mesh(namespace: namespace, addresses: :dynamic)
    addresses = for id <- 1..30, do: Address.new!(namespace: namespace, id: to_string(id))
    owner = fn a -> hd(Mesh.rank(namespace, {a.partition, a.id}, members)) end
    moving = Enum.find(addresses, &(owner.(&1) == :other@host))
    stable = Enum.find(addresses, &(owner.(&1) == here))
    late = Address.new!(namespace: namespace, id: "late")

    for invalid <- [%{late | namespace: "other"}, %{late | id: ""}, %{late | partition: 1}] do
      assert {:error, :invalid_address} = Mesh.register(mesh, invalid)
    end

    assert {:ok, %{addresses: 0}} = Mesh.stats(mesh)
    assert {:ok, ^here, 1} = Mesh.register(mesh, moving)
    assert {:ok, ^here, 1} = Mesh.register(mesh, stable)

    ref = make_ref()
    assert {:ok, @host, %{^moving => ^here}} = Mesh.request(mesh, {:prepare, ref, 1, members})
    assert {:error, :cluster_busy} = Mesh.register(mesh, late)
    assert {:error, :cluster_busy} = Mesh.register(mesh, moving)
    assert {:ok, ^here, 1} = Mesh.register(mesh, stable)
    assert {:error, :cluster_not_home} = Mesh.request(mesh, {:draining, ref, stable})
    assert :ok = Mesh.request(mesh, {:draining, ref, moving})
    assert :ok = Mesh.request(mesh, {:drained, ref, moving})
    assert {:ok, [^moving]} = Mesh.request(mesh, {:publish, ref})
    assert {:ok, :other@host, 2} = Mesh.owner(mesh, moving)
    assert {:ok, ^here, 1} = Mesh.owner(mesh, stable)

    assert :ok =
             Mesh.admitted(mesh, stable, 1, fn ->
               removal = make_ref()

               assert {:ok, @host, %{^moving => :other@host} = moves} =
                        Mesh.request(mesh, {:prepare, removal, 2, [here]})

               assert map_size(moves) == 1
               assert {:ok, ^here, 1} = Mesh.owner(mesh, stable)
               assert :ok = Mesh.request(mesh, {:abort, removal})
             end)

    assert Mesh.register(mesh, late) == {:ok, owner.(late), 2}
  end

  test "draining an Address blocks execution writes and deletes but preserves checkpoint reads" do
    {mesh, address} = fixed("west")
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
