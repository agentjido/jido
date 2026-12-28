defmodule Jido.Persistence.BedrockTest do
  use ExUnit.Case, async: false

  alias Jido.Cluster.InstanceManager
  alias Jido.Persistence.{Bedrock, Store}
  alias Jido.Test.ClusterGuest
  alias Jido.Test.Persistence.BedrockRepo

  defmodule FailingRepo do
    def transact(_fun), do: {:error, :unavailable}
    def get(_), do: nil
    def put(_, _), do: :ok
    def clear(_), do: :ok
    def get_range(_, _), do: []
  end

  setup do
    start_supervised!(BedrockRepo)
    :ok
  end

  test "options require a complete repo module and a nonempty prefix" do
    assert :ok = Bedrock.validate_options(repo: BedrockRepo)
    assert {:error, "options must be unique"} = Bedrock.validate_options(repo: BedrockRepo, prefix: "a", prefix: "b")
    assert {:error, _} = Bedrock.validate_options([])
    assert {:error, _} = Bedrock.validate_options(repo: Enum)
    assert {:error, _} = Bedrock.validate_options(repo: BedrockRepo, prefix: "")
    assert {:error, _} = Bedrock.validate_options(repo: BedrockRepo, ttl: 5)
    assert {:error, _} = Store.open({Bedrock, repo: NoSuchRepo})
  end

  test "prefixes isolate stores and scan pages in key order" do
    {:ok, a} = Store.open({Bedrock, repo: BedrockRepo, prefix: "a/"})
    {:ok, b} = Store.open({Bedrock, repo: BedrockRepo, prefix: "a/\xFF"})

    for n <- 1..5, do: assert(:ok = Store.compare_and_swap(a, "k:#{n}", :not_found, "v#{n}"))
    assert :ok = Store.compare_and_swap(a, "l:1", :not_found, "other")
    assert :ok = Store.compare_and_swap(b, "k:9", :not_found, "elsewhere")

    assert {:ok, [{"k:1", "v1"}, {"k:2", "v2"}], "k:2"} = Store.scan(a, "k:", limit: 2)
    assert {:ok, [{"k:3", "v3"}, {"k:4", "v4"}], "k:4"} = Store.scan(a, "k:", cursor: "k:2", limit: 2)
    assert {:ok, [{"k:5", "v5"}], nil} = Store.scan(a, "k:", cursor: "k:4", limit: 2)
    assert {:ok, [{"k:9", "elsewhere"}], nil} = Store.scan(b, "k:", limit: 10)
    assert {:error, :not_found} = Store.read(b, "k:1")

    assert :ok = Store.delete(a, "k:1")
    assert {:error, :not_found} = Store.read(a, "k:1")
  end

  test "pages with a binary prefix keep a key that extends the last cursor" do
    opts = [repo: BedrockRepo, prefix: "p/"]
    prefix = <<1, 255>>
    keys = [prefix, prefix <> <<0>>, prefix <> <<0, 0>>, prefix <> <<255>>]
    for key <- [<<2>> | keys], do: assert(:ok = Bedrock.put(key, key, opts))
    [a, b, c, d] = keys
    assert {:ok, [{^a, ^a}, {^b, ^b}], ^b} = Bedrock.scan(prefix, nil, 2, opts)
    assert {:ok, [{^c, ^c}, {^d, ^d}], nil} = Bedrock.scan(prefix, b, 2, opts)
  end

  test "an aborted transaction discards repeated writes and clears" do
    assert :ok = Bedrock.put("key", "saved", repo: BedrockRepo)

    assert {:error, :abort} =
             BedrockRepo.transact(fn ->
               BedrockRepo.put("jido/key", "updated")
               BedrockRepo.clear("jido/key")
               assert BedrockRepo.get("jido/key") == nil
               BedrockRepo.rollback(:abort)
             end)

    assert {:ok, "saved"} = Bedrock.get("key", repo: BedrockRepo)
  end

  test "the largest safe value survives a rejected replacement" do
    {:ok, store} = Store.open({Bedrock, repo: BedrockRepo})
    value = :binary.copy("x", 131_071)
    assert :ok = Store.compare_and_swap(store, "k", :not_found, value)
    assert {:ok, ^value, condition} = Store.read(store, "k")
    assert {:error, {:rejected, :value_too_large}} = Store.compare_and_swap(store, "k", condition, value <> "x")
    assert {:ok, ^value, ^condition} = Store.read(store, "k")
  end

  test "oversized values are rejected before a transaction and repo errors pass through" do
    {:ok, failing} = Store.open({Bedrock, repo: FailingRepo})

    for size <- [131_072, 131_073] do
      big = :binary.copy("x", size)
      assert {:error, {:rejected, :value_too_large}} = Store.compare_and_swap(failing, "big", :not_found, big)
      assert {:error, {:rejected, :value_too_large}} = Bedrock.put("big", big, repo: FailingRepo)
    end

    oversized = :binary.copy("k", 16_384)
    assert {:error, {:rejected, :key_too_large}} = Bedrock.put(oversized, "v", repo: FailingRepo)
    assert {:error, {:rejected, :key_too_large}} = Store.compare_and_swap(failing, oversized, :not_found, "v")
    assert {:error, :unavailable} = Store.read(failing, "k")
    assert {:error, {:indeterminate, :unavailable}} = Store.compare_and_swap(failing, "k", :not_found, "v")
  end

  test "a dynamic keyed manager restores Agents and recovers its catalogue from Bedrock" do
    store = {Bedrock, repo: BedrockRepo, prefix: "park/"}
    name = __MODULE__.Park
    spec = [name: name, namespace: "test/bedrock", keys: :dynamic, members: [node()], store: store]

    start_park(spec)
    assert {:ok, _} = InstanceManager.create(name, "guest", ClusterGuest)
    assert {:ok, %{agent_revision: 1}} = InstanceManager.call(name, "guest", ClusterGuest.visit())

    :ok = stop_supervised(:jido)
    :ok = stop_supervised(:manager)
    start_park(spec)
    assert {:ok, %{addresses: 1}} = InstanceManager.stats(name)
    assert {:ok, %{agent_revision: 2}} = InstanceManager.call(name, "guest", ClusterGuest.visit())
  end

  defp start_park(spec) do
    manager = start_supervised!({InstanceManager, spec}, id: :manager)
    start_supervised!({Jido, InstanceManager.options(manager)}, id: :jido)
  end
end
