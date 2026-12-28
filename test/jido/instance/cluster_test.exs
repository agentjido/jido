defmodule Jido.Instance.ClusterTest do
  use Covenant.Case, component: "jido.instance", async: true

  alias Jido.Agent.Address
  alias Jido.Instance.{Cluster, Options}
  alias Jido.Persistence.ETS

  defmodule OfflineCluster do
    use Jido,
      otp_app: :jido,
      namespace: "test-offline-cluster",
      persistence: {Jido.Persistence.ETS, table: :test_cluster_offline}

    def config(_opts), do: [cluster: [home: :first@host, generation: "one"]]
  end

  @tag obligation: "jido.instance.I12"
  test "a stopped clustered module cannot select its compiled persistence directly" do
    assert {:error, :cluster_unavailable} =
             Jido.Persistence.resolve_source(OfflineCluster, instance: OfflineCluster)
  end

  @tag obligation: "jido.instance.I12"
  test "clustering is opt-in and validates the deployment configuration before storage" do
    assert {:ok, false} = Cluster.validate(false, nil, nil)
    refute Cluster.configured?(:invalid)
    assert Cluster.configured?(cluster: [home: :first@host])

    for options <- [
          nil,
          [],
          [home: nil],
          [home: :nonode@nohost],
          [home: :home@host, home: :other@host],
          [home: :home@host, extra: true],
          [home: :home@host, rpc_timeout: :infinity],
          [home: :home@host, generation: ""]
        ] do
      assert {:error, %Jido.Error.ValidationError{}} = Cluster.validate(options, "tickets", nil)
    end

    if not Node.alive?() do
      assert {:error, %Jido.Error.ValidationError{}} =
               Options.validate(name: __MODULE__, namespace: "tickets", cluster: [home: :home@host])
    end
  end

  @tag obligation: "jido.instance.I17"
  test "a participant can only monitor the Mesh used by its store" do
    authority = self()
    gateway = {Jido.Instance.Mesh.Gateway, authority: authority}
    native = [store: gateway, execution_layout: :native, execution_compression: true]

    for store <- [gateway, native] do
      assert {:ok, %{mesh: ^authority, on_authority_loss: :stop}} =
               Cluster.validate([mesh: authority, on_authority_loss: :stop], "tickets", store)

      assert {:error, %Jido.Error.ValidationError{}} =
               Cluster.validate([mesh: Process.whereis(:init), on_authority_loss: :stop], "tickets", store)
    end
  end

  @tag obligation: "jido.instance.I12"
  test "the durable home record uses exact CAS and can be confirmed independently" do
    id = System.unique_integer([:positive])
    profile = {ETS, table: :"jido_cluster_home_test_#{id}"}
    namespace = "cluster-test-#{id}"
    first = {:first@host, "first"}
    next = {:next@host, "next"}

    assert {:error, :cluster_home_not_provisioned} = Jido.check_cluster_home(profile, namespace, first)
    assert :ok = Jido.change_cluster_home(profile, namespace, :not_found, first)
    assert {:error, :conflict} = Jido.change_cluster_home(profile, namespace, :not_found, next)
    assert :ok = Jido.check_cluster_home(profile, namespace, first)
    assert {:error, :invalid_cluster_home} = Jido.change_cluster_home(profile, namespace, first, first)

    assert :ok = Jido.change_cluster_home(profile, namespace, first, next)
    assert {:error, :conflict} = Jido.change_cluster_home(profile, namespace, first, next)
    assert {:error, :cluster_home_mismatch} = Jido.check_cluster_home(profile, namespace, first)
    assert :ok = Jido.check_cluster_home(profile, namespace, next)

    third = {:first@host, "third"}
    assert {:error, :invalid_cluster_home} = Jido.change_cluster_home(profile, namespace, next, first)
    assert :ok = Jido.change_cluster_home(profile, namespace, next, third)
    assert {:error, :invalid_cluster_home} = Jido.change_cluster_home(profile, namespace, third, {:other@host, "first"})
    assert :ok = Jido.check_cluster_home(profile, namespace, third)
    assert :ok = Jido.change_cluster_home(profile, namespace <> "-other", :not_found, first)
  end

  @tag obligation: "jido.instance.I12"
  test "concurrent moves choose one home and leave the losing generation available" do
    profile = {ETS, table: __MODULE__}
    namespace = "concurrent-home-#{System.unique_integer([:positive])}"
    initial = {:a@host, "first"}
    assert :ok = Jido.change_cluster_home(profile, namespace, :not_found, initial)

    results =
      [{:b@host, "second"}, {:c@host, "third"}]
      |> Task.async_stream(fn target ->
        {Jido.change_cluster_home(profile, namespace, initial, target), target}
      end)
      |> Enum.map(fn {:ok, result} -> result end)
      |> Enum.sort()

    assert [{:ok, winner}, {{:error, :conflict}, loser}] = results
    assert :ok = Jido.check_cluster_home(profile, namespace, winner)
    assert {:error, :invalid_cluster_home} = Jido.change_cluster_home(profile, namespace, winner, initial)
    assert :ok = Jido.change_cluster_home(profile, namespace, winner, loser)
  end

  @tag obligation: "jido.instance.I12"
  test "a lost acknowledgement reply leaves the write outcome unknown" do
    assert {:error, {:cluster_outcome_unknown, :timeout}} =
             Cluster.transport_failure(:acknowledge_turn_result, :timeout)

    assert {:error, :cluster_unavailable} = Cluster.transport_failure(:turn_result, :timeout)
  end

  @tag obligation: "jido.instance.I12"
  test "the RPC entry rejects unknown protocols and never falls back to a local instance" do
    namespace = "cluster-protocol-#{System.unique_integer([:positive])}"
    instance = __MODULE__.Local
    start_supervised!({Jido, name: instance, namespace: namespace})
    address = Address.new!(namespace: namespace, id: "agent")

    for protocol <- [:invalid, :jido_cluster_v1] do
      assert {:jido_cluster_v1, {:error, :cluster_unavailable}} =
               Jido.__cluster_dispatch__(protocol, instance, node(), "old", address, :status, [100])
    end
  end
end
