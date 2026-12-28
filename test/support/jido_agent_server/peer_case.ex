defmodule Jido.Test.AgentServer.PeerCase do
  @moduledoc """
  Isolated Erlang nodes with a Jido instance on each node.

  Peer calls control the test through standard IO. Agent commands between the
  two nodes use Erlang distribution. Set `:distributed` to `false` for tests
  that only need separate BEAM processes. Set `:connect_peers` to `false` to
  start named nodes that do not know each other. The ExUnit node stays unnamed.
  Cleanup is registered before application startup.
  """
  use ExUnit.CaseTemplate

  using do
    quote do
      @moduletag :peer

      import Jido.Test.Eventually

      import Jido.Test.AgentServer.PeerCase,
        only: [peer_call: 4, peer_call: 5, peer_eventually: 1, peer_eventually: 2]
    end
  end

  setup tags do
    jido = Jido.Test.AgentServer.PeerInstance
    cookie = if Map.get(tags, :distributed, true), do: peer_cookie()
    count = Map.get(tags, :peer_count, 2)
    peers = start_peers(cookie, jido, count)
    [{peer_a, node_a}, {peer_b, node_b} | _] = peers

    if cookie && Map.get(tags, :connect_peers, true) do
      for {peer, from} <- peers, {_, to} <- peers, from != to do
        assert peer_call(peer, Node, :connect, [to]) == true
      end
    end

    {:ok, jido: jido, peers: peers, peer_a: peer_a, peer_b: peer_b, node_a: node_a, node_b: node_b}
  end

  @doc "Calls test setup or a public API through the independent peer control channel."
  def peer_call(peer, module, function, args) do
    peer_call(peer, module, function, args, Jido.Test.Eventually.remaining_timeout(10_000))
  end

  def peer_call(peer, module, function, args, timeout) do
    :peer.call(peer, module, function, args, timeout)
  end

  @doc "Polls a peer call without permitting one call to exceed the polling deadline."
  def peer_eventually(fun, opts \\ []) when is_function(fun, 0) or is_function(fun, 1) do
    Jido.Test.Eventually.eventually(fun, opts)
  end

  defp start_peers(cookie, jido, count) when count in 2..4 do
    if cookie, do: Jido.Test.Distribution.ensure_epmd!()
    coverage_files = coverage_files()
    prefixes = Enum.take([~c"jido_dist_a", ~c"jido_dist_b", ~c"jido_dist_c", ~c"jido_dist_d"], count)

    # Enumerate once so validation and cleanup refer to the same peer processes.
    results =
      prefixes
      |> Task.async_stream(&boot_peer(&1, cookie),
        ordered: true,
        max_concurrency: 2,
        timeout: 20_000
      )
      |> Enum.to_list()

    peers =
      for {:ok, {:ok, peer, peer_node}} <- results,
          do: {peer, peer_node}

    on_exit(fn ->
      try do
        if coverage_files != [], do: collect_coverage(peers)
      after
        peers
        |> Task.async_stream(fn {peer, _peer_node} -> stop_peer(peer) end,
          max_concurrency: 2,
          timeout: 10_000
        )
        |> Enum.each(fn result -> assert result == {:ok, :ok} end)
      end
    end)

    Enum.each(results, fn result ->
      assert match?({:ok, {:ok, _peer, _peer_node}}, result),
             "peer failed to start: #{inspect(result)}"
    end)

    peers
    |> Task.async_stream(
      fn {peer, _peer_node} -> initialize_peer(peer, jido, coverage_files) end,
      ordered: true,
      max_concurrency: 2,
      timeout: 70_000
    )
    |> Enum.each(fn result -> assert result == {:ok, :ok} end)

    peers
  end

  defp peer_cookie do
    # A leading dash makes erl treat the cookie as another command-line flag.
    :crypto.strong_rand_bytes(24) |> Base.encode16() |> String.to_charlist()
  end

  defp boot_peer(_prefix, nil), do: start_peer(%{}, [])

  defp boot_peer(prefix, cookie) do
    opts = %{
      name: :peer.random_name(prefix),
      host: ~c"127.0.0.1",
      longnames: true
    }

    start_peer(opts, [~c"-setcookie", cookie, ~c"-kernel", ~c"inet_dist_use_interface", ~c"{127,0,0,1}"])
  end

  defp start_peer(opts, args),
    do: :peer.start(Map.merge(opts, %{connection: :standard_io, args: [~c"+S", ~c"2" | args], wait_boot: 15_000}))

  defp initialize_peer(peer, jido, coverage_files) do
    :ok = peer_call(peer, :code, :add_paths, [:code.get_path()])

    if coverage_files != [] do
      {:ok, _cover} = peer_call(peer, :cover, :start, [])
      results = :peer.call(peer, :cover, :compile_beam, [coverage_files], 60_000)
      assert Enum.all?(results, &match?({:ok, _module}, &1)), inspect(results)
    end

    {:ok, _apps} = peer_call(peer, Application, :ensure_all_started, [:jido])
    :ok = peer_call(peer, Jido.Test.Host, :start, [])
    :ok = peer_call(peer, :logger, :remove_handler, [:default])

    # A temporary RPC caller cannot own the long-lived Jido instance.
    {:ok, _instance} =
      peer_call(peer, Supervisor, :start_child, [
        Jido.Supervisor,
        {Jido, name: jido, namespace: "jido/peer/#{jido}"}
      ])

    :ok
  end

  defp stop_peer(peer) do
    ref = Process.monitor(peer)
    if Process.alive?(peer), do: :peer.stop(peer)
    assert_receive {:DOWN, ^ref, :process, ^peer, _reason}, 5_000
    :ok
  end

  defp coverage_files do
    if Process.whereis(:cover_server) do
      root = File.cwd!()
      lib_root = Path.join(root, "lib/jido")
      facade = Path.join(root, "lib/jido.ex")

      for module <- :cover.modules(),
          {:file, _cover_file} <- [:cover.is_compiled(module)],
          beam = Application.app_dir(:jido, ["ebin", "#{module}.beam"]) |> to_string(),
          File.regular?(beam),
          source = module.module_info(:compile)[:source] |> to_string() |> Path.expand(),
          source == facade or String.starts_with?(source, lib_root <> "/"),
          do: String.to_charlist(beam)
    else
      []
    end
  end

  # Peers export independently. Import each file in the parent, even when
  # another test VM is also collecting coverage on this machine.
  defp collect_coverage(peers) do
    dir = Path.join(System.tmp_dir!(), "jido-peers-#{System.pid()}-#{System.unique_integer([:positive])}")
    File.mkdir!(dir)

    try do
      peers
      |> Enum.filter(fn {peer, _} -> Process.alive?(peer) end)
      |> Task.async_stream(
        fn {peer, _} ->
          path = Path.join(dir, "#{System.unique_integer([:positive])}.coverdata") |> String.to_charlist()
          :ok = :peer.call(peer, :cover, :export, [path], 60_000)
          path
        end,
        max_concurrency: 2,
        ordered: false,
        timeout: 65_000
      )
      |> Enum.each(fn {:ok, path} -> :ok = :cover.import(path) end)
    after
      File.rm_rf!(dir)
    end
  end
end
