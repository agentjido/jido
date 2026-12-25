defmodule Jido.Cluster.InstanceManagerLeaseTest do
  use ExUnit.Case, async: true
  use Covenant.Case, component: "jido.instance", async: true

  alias Jido.Cluster.InstanceManager
  alias Jido.Persistence.Store

  @moduletag :tmp_dir
  @moduletag obligation: "jido.instance.I19"

  @namespace "test/keyed/lease"
  @key "jido:mesh-lease:v3:" <> @namespace

  # Delegates to the File Store until the test sets its failure flag.
  defmodule FlakyStore do
    @behaviour Jido.Persistence.Store
    alias Jido.Persistence.File, as: FileStore

    def validate_options(opts), do: FileStore.validate_options(Keyword.delete(opts, :flag))
    def get(key, opts), do: if(down?(opts), do: {:error, :unavailable}, else: FileStore.get(key, files(opts)))
    def put(key, value, opts), do: FileStore.put(key, value, files(opts))
    def delete(key, opts), do: FileStore.delete(key, files(opts))
    def scan(prefix, cursor, limit, opts), do: FileStore.scan(prefix, cursor, limit, files(opts))

    def compare_and_swap(key, expected, value, opts),
      do:
        if(down?(opts), do: {:error, :unavailable}, else: FileStore.compare_and_swap(key, expected, value, files(opts)))

    defp files(opts), do: Keyword.delete(opts, :flag)
    defp down?(opts), do: :persistent_term.get(opts[:flag], false)
  end

  defp spec(c, name, lease, store \\ nil) do
    [
      name: Module.concat(__MODULE__, name),
      namespace: @namespace,
      keys: ["guest"],
      members: [node()],
      store: store || {Jido.Persistence.File, path: c.tmp_dir},
      authority_lease: lease
    ]
  end

  test "lease options are validated at authority start", c do
    Process.flag(:trap_exit, true)

    for bad <- [:yes, [ttl: 10], [ttl: "1s"], [{:ttl}]] do
      assert {:error, {:invalid_option, :authority_lease}} = InstanceManager.start_link(spec(c, Bad, bad))
    end
  end

  test "a second authority on the same Store is refused until the first lease expires", c do
    Process.flag(:trap_exit, true)
    first = start_supervised!({InstanceManager, spec(c, First, ttl: 600)}, id: :first)
    assert {:error, :authority_lease_held} = InstanceManager.start_link(spec(c, Second, ttl: 600))

    # Renewal keeps the lease past its first TTL.
    Process.sleep(900)
    assert Process.alive?(first)
    assert {:error, :authority_lease_held} = InstanceManager.start_link(spec(c, Second, ttl: 600))

    # A killed authority cannot release the lease; the next one waits for expiry.
    Process.exit(first, :kill)
    assert {:error, :authority_lease_held} = InstanceManager.start_link(spec(c, Second, ttl: 600))
    Process.sleep(700)
    assert {:ok, second} = InstanceManager.start_link(spec(c, Second, ttl: 600))
    assert {:ok, 1, _} = InstanceManager.topology(second)
  end

  test "an authority whose lease was taken stops at its next renewal", c do
    manager = start_supervised!({InstanceManager, spec(c, Taken, ttl: 300)}, id: :taken)
    ref = Process.monitor(manager)
    {:ok, store} = Store.open({Jido.Persistence.File, path: c.tmp_dir})
    {:ok, _, condition} = Store.read(store, @key)
    other = :erlang.term_to_binary({"other", node(), System.os_time(:millisecond) + 60_000})
    assert :ok = Store.compare_and_swap(store, @key, condition, other)
    assert_receive {:DOWN, ^ref, :process, ^manager, {:shutdown, :authority_lease_lost}}, 300
  end

  test "an authority that cannot renew stops before its lease expires", c do
    flag = {__MODULE__, c.test}
    store = {FlakyStore, path: c.tmp_dir, flag: flag}
    manager = start_supervised!({InstanceManager, spec(c, Cut, [ttl: 300], store)}, id: :cut)
    ref = Process.monitor(manager)
    :persistent_term.put(flag, true)
    on_exit(fn -> :persistent_term.erase(flag) end)
    {:ok, files} = Store.open({Jido.Persistence.File, path: c.tmp_dir})
    {:ok, record, _} = Store.read(files, @key)
    {_, _, expires} = :erlang.binary_to_term(record)

    assert_receive {:DOWN, ^ref, :process, ^manager, {:shutdown, :authority_lease_lost}}, 600
    assert System.os_time(:millisecond) < expires
    # The stop is not a lease handoff: the last record keeps its holder until it expires.
    assert {:ok, ^record, _} = Store.read(files, @key)
  end
end
