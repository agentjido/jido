defmodule Jido.Cluster.InstanceManagerLeaseTest do
  # Exercise real lease deadlines without competing with parallel coverage tests.
  use Covenant.Case, component: "jido.instance", async: false

  import Jido.Test.Eventually, only: [eventually: 2]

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

    def compare_and_swap(key, expected, value, opts) do
      case :persistent_term.get(opts[:flag], false) do
        true ->
          {:error, :unavailable}

        {:late_reply, ^key} ->
          # The Store commits the lease but only confirms it after expiry.
          :ok = FileStore.compare_and_swap(key, expected, value, files(opts))
          {_, _, expires} = :erlang.binary_to_term(value, [:safe])
          Jido.Test.Eventually.eventually(fn -> System.os_time(:millisecond) >= expires end, timeout: 5_000)
          :ok

        {:takeover, other} ->
          # Another writer wins between the authority's read and its release.
          :ok = FileStore.compare_and_swap(key, expected, other, files(opts))
          FileStore.compare_and_swap(key, expected, value, files(opts))

        _ ->
          FileStore.compare_and_swap(key, expected, value, files(opts))
      end
    end

    defp files(opts), do: Keyword.delete(opts, :flag)
    defp down?(opts), do: :persistent_term.get(opts[:flag], false) == true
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

  test "supervised shutdown, normal stop and planned shutdown allow immediate replacement", c do
    spec = {InstanceManager, spec(c, Planned, ttl: 60_000)}
    start_supervised!(spec, id: :first)
    stop_supervised!(:first)

    second = start_supervised!(spec, id: :second)
    assert :ok = GenServer.stop(second)
    third = start_supervised!(spec, id: :third)
    assert :ok = GenServer.stop(third, {:shutdown, :deploy})
    fourth = start_supervised!(spec, id: :fourth)
    assert {:ok, 1, _} = InstanceManager.topology(fourth)
  end

  test "clean shutdown never expires a different token, even if it changes during release", c do
    for phase <- [:before_read, :before_swap] do
      flag = {__MODULE__, c.test, phase}
      path = Path.join(c.tmp_dir, Atom.to_string(phase))
      store = {FlakyStore, path: path, flag: flag}
      manager = start_supervised!({InstanceManager, spec(c, Race, [ttl: 60_000], store)}, id: phase)
      {:ok, files} = Store.open({Jido.Persistence.File, path: path})
      other = :erlang.term_to_binary({"other", node(), System.os_time(:millisecond) + 60_000})

      case phase do
        :before_read ->
          {:ok, _, condition} = Store.read(files, @key)
          assert :ok = Store.compare_and_swap(files, @key, condition, other)

        :before_swap ->
          :persistent_term.put(flag, {:takeover, other})
          on_exit(fn -> :persistent_term.erase(flag) end)
      end

      assert :ok = GenServer.stop(manager)
      assert {:ok, ^other, _} = Store.read(files, @key)
    end
  end

  test "a crash, loss of authority or unavailable Store leaves the last lease intact", c do
    for reason <- [:crash, {:shutdown, :authority_lease_lost}, :shutdown] do
      flag = {__MODULE__, c.test, reason}
      path = Path.join(c.tmp_dir, inspect(reason))
      store = {FlakyStore, path: path, flag: flag}
      manager = start_supervised!({InstanceManager, spec(c, Fault, [ttl: 60_000], store)}, id: reason)
      {:ok, files} = Store.open({Jido.Persistence.File, path: path})
      assert {:ok, record, _} = Store.read(files, @key)

      if reason == :shutdown do
        :persistent_term.put(flag, true)
        on_exit(fn -> :persistent_term.erase(flag) end)
      end

      assert :ok = GenServer.stop(manager, reason)
      assert {:ok, ^record, _} = Store.read(files, @key)
    end
  end

  test "a second authority on the same Store is refused until a crashed holder's lease expires", c do
    Process.flag(:trap_exit, true)
    {:ok, files} = Store.open({Jido.Persistence.File, path: c.tmp_dir})
    first = start_supervised!({InstanceManager, spec(c, First, ttl: 6_000)}, id: :first)
    replacement = spec(c, Second, ttl: 6_000)
    {token, _, initial_expiry} = read_lease(files)
    assert {:error, :authority_lease_held} = InstanceManager.start_link(replacement)

    # A real renewal must keep the same token past the initial deadline.
    await_expiry(initial_expiry)
    assert Process.alive?(first)
    assert {^token, _, renewed_expiry} = read_lease(files)
    assert renewed_expiry > initial_expiry
    assert {:error, :authority_lease_held} = InstanceManager.start_link(replacement)

    # A final renewal can race with the kill. Check the actual last deadline.
    ref = Process.monitor(first)
    Process.exit(first, :kill)
    assert_receive {:DOWN, ^ref, :process, ^first, :killed}, 2_000
    assert {^token, _, last_expiry} = read_lease(files)
    assert last_expiry >= renewed_expiry
    assert {:error, :authority_lease_held} = InstanceManager.start_link(replacement)
    await_expiry(last_expiry)
    second = start_supervised!({InstanceManager, replacement}, id: :second)
    assert {:ok, 1, _} = InstanceManager.topology(second)
  end

  test "a late successful write cannot start or renew an expired authority", c do
    flag = {__MODULE__, c.test}
    store = {FlakyStore, path: c.tmp_dir, flag: flag}
    on_exit(fn -> :persistent_term.erase(flag) end)
    :persistent_term.put(flag, {:late_reply, @key})

    assert {:error, {:authority_lease_lost, _}} =
             start_supervised({InstanceManager, spec(c, Late, [ttl: 300], store)}, id: :late)

    :persistent_term.erase(flag)
    manager = start_supervised!({InstanceManager, spec(c, Renew, [ttl: 1_500], store)}, id: :renew)
    ref = Process.monitor(manager)
    :persistent_term.put(flag, {:late_reply, @key})
    assert_receive {:DOWN, ^ref, :process, ^manager, {:shutdown, :authority_lease_lost}}, 5_000
    assert {:ok, _} = start_supervised({InstanceManager, spec(c, Next, ttl: 60_000)}, id: :next)
  end

  defp read_lease(files) do
    {:ok, bytes, _} = Store.read(files, @key)
    :erlang.binary_to_term(bytes, [:safe])
  end

  defp await_expiry(expires) do
    eventually(fn -> System.os_time(:millisecond) >= expires end, interval: 25, timeout: 10_000)
  end

  test "a competing write during renewal stops the old holder without another retry", c do
    flag = {__MODULE__, c.test}
    store = {FlakyStore, path: c.tmp_dir, flag: flag}
    manager = start_supervised!({InstanceManager, spec(c, Contended, [ttl: 60_000], store)})
    ref = Process.monitor(manager)
    other = :erlang.term_to_binary({"other", node(), System.os_time(:millisecond) + 60_000})
    :persistent_term.put(flag, {:takeover, other})
    on_exit(fn -> :persistent_term.erase(flag) end)

    send(manager, :renew_lease)
    assert_receive {:DOWN, ^ref, :process, ^manager, {:shutdown, :authority_lease_lost}}, 2_000
    assert {:ok, ^other, _} = Store.read(store, @key)
  end

  test "an authority whose lease was taken stops at its next renewal", c do
    manager = start_supervised!({InstanceManager, spec(c, Taken, ttl: 1_500)}, id: :taken)
    ref = Process.monitor(manager)
    {:ok, store} = Store.open({Jido.Persistence.File, path: c.tmp_dir})
    {:ok, _, condition} = Store.read(store, @key)
    other = :erlang.term_to_binary({"other", node(), System.os_time(:millisecond) + 60_000})
    assert :ok = Store.compare_and_swap(store, @key, condition, other)
    assert_receive {:DOWN, ^ref, :process, ^manager, {:shutdown, :authority_lease_lost}}, 1_500
    assert {:ok, ^other, _} = Store.read(store, @key)
  end

  test "an authority that cannot renew stops before its lease expires", c do
    flag = {__MODULE__, c.test}
    store = {FlakyStore, path: c.tmp_dir, flag: flag}
    # Give the observer a full second between the second renewal and expiry,
    # even when the contract suite runs with coverage on a busy scheduler.
    ttl = 3_000
    manager = start_supervised!({InstanceManager, spec(c, Cut, [ttl: ttl], store)}, id: :cut)
    ref = Process.monitor(manager)
    :persistent_term.put(flag, true)
    on_exit(fn -> :persistent_term.erase(flag) end)
    {:ok, files} = Store.open({Jido.Persistence.File, path: c.tmp_dir})
    {:ok, record, _} = Store.read(files, @key)
    {_, _, expires} = :erlang.binary_to_term(record, [:safe])

    assert_receive {:DOWN, ^ref, :process, ^manager, {:shutdown, :authority_lease_lost}}, ttl
    assert System.os_time(:millisecond) < expires
    # The stop is not a lease handoff: the last record keeps its holder until it expires.
    assert {:ok, ^record, _} = Store.read(files, @key)
  end
end
