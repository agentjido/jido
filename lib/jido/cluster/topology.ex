defmodule Jido.Cluster.Topology do
  @moduledoc "Preview `Jido.Cluster.InstanceManager` placement for a string key in an explicit membership."
  alias Jido.Instance.Mesh

  @doc "Return the first candidate. An empty topology has no primary."
  @spec owner_node(String.t(), String.t(), [node()]) :: node() | nil
  def owner_node(namespace, key, members), do: List.first(Mesh.rank(namespace, {nil, key}, members))
end
