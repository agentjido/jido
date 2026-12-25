defmodule Jido.Cluster.FormationTest do
  # Removes a library from the code path, so it cannot run beside other tests.
  use ExUnit.Case, async: false
  use Covenant.Case, component: "jido.instance", async: false

  alias Jido.Cluster.Formation

  @moduletag obligation: "jido.instance.I20"

  test "topologies start libcluster and a query starts dns_cluster" do
    topologies = [jido_test: [strategy: Cluster.Strategy.Epmd, config: [hosts: []]]]
    pid = start_supervised!({Formation, topologies: topologies, name: __MODULE__.Formation})
    assert Process.whereis(__MODULE__.Formation) == pid
    assert [{:jido_test, _, :worker, [Cluster.Strategy.Epmd]}] = Supervisor.which_children(pid)

    assert %{start: {DNSCluster, :start_link, [[query: :ignore]]}} = Formation.child_spec(query: :ignore)
    assert start_supervised({Formation, query: :ignore}) in [{:ok, :undefined}, :ignore]
  end

  test "a missing library or an ambiguous option raises a clear error" do
    assert_raise ArgumentError, ~r/exactly one of :topologies .* or :query/, fn -> Formation.child_spec([]) end
    assert_raise ArgumentError, ~r/exactly one/, fn -> Formation.child_spec(topologies: [], query: "x") end

    ebin = :code.which(DNSCluster) |> Path.dirname()
    true = :code.del_path(String.to_charlist(ebin))
    :code.purge(DNSCluster)
    true = :code.delete(DNSCluster)

    try do
      assert_raise ArgumentError, ~r/needs DNSCluster; add :dns_cluster to your dependencies/, fn ->
        Formation.child_spec(query: "park.internal")
      end
    after
      true = :code.add_patha(String.to_charlist(ebin))
      {:module, DNSCluster} = Code.ensure_loaded(DNSCluster)
    end
  end
end
