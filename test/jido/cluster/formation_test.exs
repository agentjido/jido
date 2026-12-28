defmodule Jido.Cluster.FormationTest do
  # Removes a library from the code path, so it cannot run beside other tests.
  use Covenant.Case, component: "jido.instance", async: false

  alias Jido.Cluster.Formation

  @moduletag obligation: "jido.instance.I20"

  test "topologies start libcluster and a query starts dns_cluster" do
    topologies = [jido_test: [strategy: Cluster.Strategy.Epmd, config: [hosts: []]]]
    pid = start_supervised!({Formation, topologies: topologies, name: __MODULE__.Formation})
    assert Process.whereis(__MODULE__.Formation) == pid
    assert [{:jido_test, _, :worker, [Cluster.Strategy.Epmd]}] = Supervisor.which_children(pid)

    for opts <- [[query: :ignore], [query: :ignore, name: __MODULE__.DNS, interval: 2_000]] do
      assert %{id: {Formation, name}, start: {DNSCluster, :start_link, [^opts]}} = Formation.child_spec(opts)
      assert name == Keyword.get(opts, :name, DNSCluster)
    end

    assert start_supervised({Formation, query: :ignore}) in [{:ok, :undefined}, :ignore]
  end

  test "a missing library or an ambiguous option raises a clear error" do
    for opts <- [[], [topologies: [], query: "x"]] do
      assert_raise ArgumentError, ~r/exactly one of :topologies .* or :query/, fn -> Formation.child_spec(opts) end
    end

    ebin = DNSCluster |> :code.which() |> Path.dirname() |> String.to_charlist()
    true = :code.del_path(ebin)

    try do
      :code.purge(DNSCluster)
      true = :code.delete(DNSCluster)

      assert_raise ArgumentError, ~r/needs DNSCluster; add :dns_cluster to your dependencies/, fn ->
        Formation.child_spec(query: "park.internal")
      end
    after
      true = :code.add_patha(ebin)
      {:module, DNSCluster} = Code.ensure_loaded(DNSCluster)
    end
  end
end
