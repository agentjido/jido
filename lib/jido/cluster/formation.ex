defmodule Jido.Cluster.Formation do
  @moduledoc """
  Start node discovery next to a cluster manager with libcluster or dns_cluster.

  Connecting nodes never grants ownership. A `Jido.Cluster.InstanceManager`
  places keys only on its explicit members, or on `rebalance` candidates.
  Jido has no dependency on either library; add the one you use to your
  application's dependencies.

      children = [
        {Jido.Cluster.Formation, topologies: [park: [strategy: Cluster.Strategy.Gossip]]},
        # or: {Jido.Cluster.Formation, query: "park.internal"}
        ...
      ]

  `:topologies` starts libcluster's `Cluster.Supervisor`; the optional `:name`
  names it. `:query` starts `DNSCluster`, and the other options pass to it.
  A missing library raises an `ArgumentError` that names the dependency.
  """

  @libcluster Cluster.Supervisor
  @dns_cluster DNSCluster

  @doc "Return the child specification for the selected discovery library."
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts) do
    case {Keyword.has_key?(opts, :topologies), Keyword.has_key?(opts, :query)} do
      {true, false} ->
        require_library!(@libcluster, ":libcluster", ":topologies")
        name = Keyword.get(opts, :name, __MODULE__)
        Supervisor.child_spec({@libcluster, [Keyword.fetch!(opts, :topologies), [name: name]]}, id: {__MODULE__, name})

      {false, true} ->
        require_library!(@dns_cluster, ":dns_cluster", ":query")
        Supervisor.child_spec({@dns_cluster, opts}, id: {__MODULE__, Keyword.get(opts, :name, DNSCluster)})

      _ ->
        raise ArgumentError,
              "Jido.Cluster.Formation needs exactly one of :topologies (libcluster) or :query (dns_cluster)"
    end
  end

  defp require_library!(module, dependency, option) do
    unless Code.ensure_loaded?(module) do
      raise ArgumentError,
            "Jido.Cluster.Formation with #{option} needs #{inspect(module)}; add #{dependency} to your dependencies"
    end
  end
end
