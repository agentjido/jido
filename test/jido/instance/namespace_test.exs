defmodule Jido.Instance.NamespaceTest do
  use Covenant.Case, component: "jido.instance", async: false

  import Jido.Test.Eventually

  alias Jido.Instance.{Names, RuntimeStore}

  @tag obligation: "jido.instance.I3"
  test "one concurrent startup owns the namespace until its supervisor exits" do
    namespace = "test/concurrent-namespace"
    names = [__MODULE__.First, __MODULE__.Second]

    results =
      names
      |> Task.async_stream(fn name ->
        result = Jido.start(name: name, namespace: namespace)
        if match?({:ok, _pid}, result), do: Process.unlink(elem(result, 1))
        {name, result}
      end)
      |> Enum.map(fn {:ok, result} -> result end)

    assert [{owner, {:ok, owner_pid}}] = Enum.filter(results, &match?({_, {:ok, _}}, &1))
    assert [{other, {:error, error}}] = Enum.filter(results, &match?({_, {:error, _}}, &1))
    assert :jido_namespace_already_bound == Jido.Error.code(error)
    assert namespace == RuntimeStore.instance_namespace(owner)
    assert is_nil(RuntimeStore.instance_namespace(other))

    on_exit(fn -> if Process.alive?(owner_pid), do: Supervisor.stop(owner_pid) end)
    assert :ok = Supervisor.stop(owner_pid)
    assert {:ok, _pid} = start_supervised({Jido, name: other, namespace: namespace})
  end

  @tag obligation: "jido.instance.I3"
  test "concurrent starts of the same name wait for failed admission and can retry" do
    name = __MODULE__.Contender
    namespace = "test/namespace-concurrent-failure"
    start_supervised!({Jido, name: __MODULE__.Owner, namespace: namespace})

    :sys.suspend(:global_name_server)

    try do
      first = Task.async(fn -> Jido.start(name: name, namespace: namespace) end)
      assert_eventually(is_pid(Process.whereis(name)))
      second = Task.async(fn -> Jido.start(name: name, namespace: namespace) end)
      assert Task.yield(second, 50) == nil

      :sys.resume(:global_name_server)

      for task <- [first, second] do
        assert {:error, error} = Task.await(task)
        assert Jido.Error.code(error) == :jido_namespace_already_bound
      end
    after
      :sys.resume(:global_name_server)
    end

    assert {:ok, _pid} = start_supervised({Jido, name: name, namespace: namespace <> "/new"})
  end

  @tag obligation: "jido.instance.I3"
  test "startup rejects a name held by an unrelated process" do
    name = __MODULE__.Unrelated
    pid = start_supervised!({Agent, fn -> :unrelated end})
    true = Process.register(pid, name)

    assert {:error, {:already_started, ^pid}} = Jido.start(name: name)
    assert Agent.get(pid, & &1) == :unrelated
  end

  @tag obligation: "jido.instance.I3"
  test "an invalid instance identifier yields an address validation error" do
    assert {:error, error} = Jido.agent_address("NotAnAtom", "agent")
    assert Jido.Error.code(error) == :jido_namespace_required
  end

  @tag obligation: "jido.instance.I3"
  test "a failed manifest check releases the name and namespace before an immediate retry" do
    name = __MODULE__.Manifest
    namespace = "test/namespace-invalid-manifest"
    key = "jido:namespace:v3:" <> Base.url_encode64(namespace, padding: false)
    table_opts = [table: :jido_namespace_invalid_manifest]
    store = Jido.Persistence.ETS
    opts = [name: name, namespace: namespace, persistence: {store, table_opts}]

    assert :ok = store.put(key, "invalid manifest", table_opts)
    on_exit(fn -> store.delete(key, table_opts) end)

    for _attempt <- 1..10 do
      assert {:error, :invalid_persistence_namespace_manifest} = Jido.start_link(opts)
      assert Process.whereis(name) == nil
    end

    assert :ok = store.delete(key, table_opts)
    assert {:ok, _pid} = start_supervised({Jido, opts})
  end

  @tag obligation: "jido.instance.I3"
  test "failed child startup releases the namespace" do
    namespace = "test/failed-namespace-start"
    failed = __MODULE__.Failed
    lock = start_supervised!({Task.Supervisor, name: Names.task_supervisor(failed)})

    # Bypass the startup check for old children to exercise failure after claiming the namespace.
    assert {:ok, opts, cluster} = Jido.Instance.Options.validate([name: failed, namespace: namespace], :start)

    starter =
      Task.async(fn ->
        Process.flag(:trap_exit, true)
        Supervisor.start_link(Jido, {opts, cluster}, name: failed)
      end)

    assert {:error, {:shutdown, {:failed_to_start_child, _, {:already_started, ^lock}}}} = Task.await(starter)
    assert Process.alive?(lock)

    assert {:ok, _pid} =
             start_supervised({Jido, name: __MODULE__.Replacement, namespace: namespace})
  end

  @tag obligation: "jido.instance.I3"
  test "an application restart cannot admit a second owner while the first Instance lives" do
    name = __MODULE__.SurvivesRestart
    namespace = "test/namespace-application-restart"
    owner = start_supervised!({Jido, name: name, namespace: namespace})
    assert :ok = Application.stop(:jido)

    try do
      assert Process.alive?(owner)
      assert {:ok, %{namespace: ^namespace}} = Jido.agent_address(name, "agent")
      assert {:ok, _apps} = Application.ensure_all_started(:jido)
      assert {:error, error} = Jido.start_link(name: __MODULE__.Duplicate, namespace: namespace)
      assert Jido.Error.code(error) == :jido_namespace_already_bound
    after
      {:ok, _apps} = Application.ensure_all_started(:jido)
    end
  end
end
