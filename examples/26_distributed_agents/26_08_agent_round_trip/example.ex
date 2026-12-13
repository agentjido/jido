defmodule Jido.Examples.DistributedAgents.RoundTrip do
  @moduledoc "Move one dedicated namespace between stopped Jido instances."

  def options(instance, address, profile, {home, generation}) do
    [name: instance, namespace: address.namespace, persistence: profile, cluster: [home: home, generation: generation]]
  end

  @doc "Call only after stopping both instance trees and disabling their restart."
  def move(profile, address, current, target) do
    with :ok <- Jido.change_cluster_home(profile, address.namespace, current, target) do
      Jido.check_cluster_home(profile, address.namespace, target)
    end
  end
end
