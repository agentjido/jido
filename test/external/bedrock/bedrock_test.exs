defmodule Jido.Persistence.External.BedrockTest do
  use ExUnit.Case, async: false

  import Jido.Test.Case, only: [unique_id: 0, unique_id: 1]
  import Jido.Test.Eventually, only: [eventually: 2]

  alias Jido.Cluster.InstanceManager
  alias Jido.Persistence.Store

  @moduletag :service
  @moduletag persistence_profile: :bedrock_live
  @moduletag timeout: 120_000

  defmodule Cluster do
    use Bedrock.Cluster, otp_app: :bedrock, name: "jido_store_contract"
  end

  defmodule Repo do
    use Bedrock.Repo, cluster: Cluster
  end

  use Jido.Test.Persistence.Contracts.Store

  setup_all do
    {:ok, _} = Application.ensure_all_started(:bedrock)
    start_distribution()
    root = Path.join(System.tmp_dir!(), unique_id("jido-bedrock"))
    File.mkdir!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    configure(:bedrock, Cluster, cluster_config(root))
    start_supervised!(Cluster)

    eventually(
      fn ->
        match?({:ok, %{sequencer: pid}} when is_pid(pid), Cluster.fetch_transaction_system_layout())
      end,
      timeout: 30_000,
      interval: 50
    )

    :ok
  end

  setup do
    prefix = unique_id("store") <> "/"
    adapter = Jido.Test.Persistence.Profiles.fetch!(:bedrock_live).adapter
    {:ok, store} = Store.open({adapter, repo: Repo, prefix: prefix})
    {:ok, store: store, prefix: prefix}
  end

  test "the live repo satisfies the binary adapter contract", %{store: {adapter, opts}} do
    assert :ok = Jido.Test.Persistence.AdapterConformance.assert_binary_get_and_cas(adapter, opts, :bedrock_live)
  end

  test "binary data at the key and value limits round-trips and larger writes are rejected", c do
    key = :binary.copy("k", 16 * 1024 - byte_size(c.prefix))
    value = :binary.copy(<<0, 255>>, 65_535) <> <<0>>
    assert :ok = Store.compare_and_swap(c.store, key, :not_found, value)
    assert {:ok, ^value, condition} = Store.read(c.store, key)
    assert {:error, {:rejected, :key_too_large}} = Store.compare_and_swap(c.store, key <> "x", :not_found, "")
    assert {:error, {:rejected, :value_too_large}} = Store.compare_and_swap(c.store, key, condition, value <> "x")
    assert {:ok, ^value, _} = Store.read(c.store, key)
    assert :ok = Store.delete(c.store, key)
    assert {:error, :not_found} = Store.read(c.store, key)
  end

  test "scan visits every matching key once across page boundaries", c do
    entries = for n <- 1..129, do: {"items/" <> <<n::16>>, <<n>>}

    assert :ok =
             Repo.transact(fn ->
               :ok = Repo.put(c.prefix <> "other", "outside")
               Enum.each(entries, fn {key, value} -> :ok = Repo.put(c.prefix <> key, value) end)
             end)

    cursor =
      entries
      |> Enum.chunk_every(16)
      |> Enum.reduce(nil, fn expected, cursor ->
        assert {:ok, ^expected, next} = Store.scan(c.store, "items/", limit: 16, cursor: cursor)
        if length(expected) == 16, do: assert(next == elem(List.last(expected), 0))
        next
      end)

    assert is_nil(cursor)
  end

  test "one authority renews its lease, excludes a rival and releases on shutdown", c do
    namespace = unique_id("lease")
    opts = [namespace: namespace, keys: ["one"], members: [node()], store: c.store, authority_lease: [ttl: 6_000]]
    key = "jido:mesh-lease:v3:" <> namespace
    first = {InstanceManager, [name: __MODULE__.First] ++ opts}
    second = {InstanceManager, [name: __MODULE__.Second] ++ opts}

    start_supervised!(first, id: :first)
    assert {:ok, record, _} = Store.read(c.store, key)
    assert {:error, {:authority_lease_held, _}} = start_supervised(second, id: :rival)

    eventually(
      fn ->
        {:ok, renewed, _} = Store.read(c.store, key)
        renewed != record
      end,
      timeout: 5_000,
      interval: 100
    )

    stop_supervised!(:first)
    replacement = start_supervised!(second, id: :replacement)
    assert {:ok, 1, _} = InstanceManager.topology(replacement)
  end

  defp start_distribution do
    unless Node.alive?() do
      Jido.Test.Distribution.ensure_epmd!()
      configure(:kernel, :inet_dist_use_interface, {127, 0, 0, 1})
      {:ok, _} = Node.start(:"jido_bedrock_#{System.pid()}@127.0.0.1", :longnames)
      on_exit(fn -> Node.stop() end)
    end
  end

  defp configure(app, key, value) do
    previous = Application.fetch_env(app, key)
    Application.put_env(app, key, value)

    on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(app, key, old)
        :error -> Application.delete_env(app, key)
      end
    end)
  end

  defp cluster_config(root) do
    [
      capabilities: [:coordination, :log, :materializer],
      path_to_descriptor: Path.join(root, "bedrock.cluster"),
      object_storage:
        Bedrock.ObjectStorage.backend(Bedrock.ObjectStorage.LocalFilesystem, root: Path.join(root, "objects")),
      coordinator: [path: Path.join(root, "coordinator"), persistent: true],
      worker: [path: Path.join(root, "workers")],
      durability_mode: :relaxed,
      durability: [desired_replication_factor: 1, desired_logs: 1]
    ]
  end
end
