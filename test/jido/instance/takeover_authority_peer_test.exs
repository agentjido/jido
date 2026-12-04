defmodule Jido.Instance.TakeoverAuthorityPeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.Test.Instance.TakeoverAuthority

  @moduletag :tmp_dir

  @table :takeover_authority
  @waiting %{id: "approval", status: :waiting, revision: 1}
  @complete %{id: "approval", status: :complete, revision: 2}
  @stale {:error, {:rejected, :stale_grant}}

  setup c do
    assert :stopped = peer_call(c.peer_b, :mnesia, :stop, [])
    assert :ok = peer_call(c.peer_b, Application, :put_env, [:mnesia, :dir, String.to_charlist(c.tmp_dir)])
    assert :ok = peer_call(c.peer_b, :mnesia, :create_schema, [[c.node_b]])
    assert :ok = peer_call(c.peer_b, :mnesia, :start, [])

    assert {:atomic, :ok} =
             peer_call(c.peer_b, :mnesia, :create_table, [
               @table,
               [attributes: [:key, :value], disc_copies: [c.node_b]]
             ])

    assert {:ok, _authority} = peer_call(c.peer_b, TakeoverAuthority, :start, [@table, c.node_a])
    assert {home, _, 1} = grant = peer_call(c.peer_b, TakeoverAuthority, :grant, [@table])
    assert home == c.node_a
    assert :ok = from_home(c, :admit, [@table, grant])
    assert :ok = from_home(c, :commit, [@table, grant, :not_found, @waiting])
    %{grant: grant}
  end

  test "a partition transfers authority while the old home still lives", c do
    cookie = peer_call(c.peer_a, Node, :get_cookie, [])
    assert true = peer_call(c.peer_a, Node, :set_cookie, [c.node_b, :blocked_from_a])
    assert true = peer_call(c.peer_b, Node, :set_cookie, [c.node_a, :blocked_from_b])
    assert true = peer_call(c.peer_b, Node, :disconnect, [c.node_a])
    standby_grant = wait_for_takeover(c)
    assert c.node_a == peer_call(c.peer_a, Node, :self, [])
    assert @waiting == peer_call(c.peer_b, TakeoverAuthority, :read, [@table])

    assert true = peer_call(c.peer_a, Node, :set_cookie, [c.node_b, cookie])
    assert true = peer_call(c.peer_b, Node, :set_cookie, [c.node_a, cookie])
    assert true = peer_call(c.peer_a, Node, :connect, [c.node_b])

    # The old write still matches the saved record. Only its grant has changed.
    assert @stale == from_home(c, :admit, [@table, c.grant])
    assert @stale == from_home(c, :commit, [@table, c.grant, @waiting, @complete])
    assert @waiting == peer_call(c.peer_b, TakeoverAuthority, :read, [@table])
    assert :ok = peer_call(c.peer_b, TakeoverAuthority, :admit, [@table, standby_grant])
    assert :ok = peer_call(c.peer_b, TakeoverAuthority, :commit, [@table, standby_grant, @waiting, @complete])
    assert @complete == peer_call(c.peer_b, TakeoverAuthority, :read, [@table])
    assert standby_grant == peer_call(c.peer_b, TakeoverAuthority, :grant, [@table])
  end

  test "loss of the home permits one standby commit of the saved record", c do
    ref = Process.monitor(c.peer_a)
    assert :ok = :peer.cast(c.peer_a, :erlang, :halt, [1])
    assert_receive {:DOWN, ^ref, :process, _, _}, 5_000
    standby_grant = wait_for_takeover(c)
    assert @waiting == peer_call(c.peer_b, TakeoverAuthority, :read, [@table])
    assert :ok = peer_call(c.peer_b, TakeoverAuthority, :commit, [@table, standby_grant, @waiting, @complete])

    assert {:error, :conflict} =
             peer_call(c.peer_b, TakeoverAuthority, :commit, [@table, standby_grant, @waiting, @complete])

    assert @complete == peer_call(c.peer_b, TakeoverAuthority, :read, [@table])
  end

  defp wait_for_takeover(c) do
    peer_eventually(fn ->
      case peer_call(c.peer_b, TakeoverAuthority, :grant, [@table]) do
        {node, _, 2} = grant when node == c.node_b -> grant
        _waiting -> nil
      end
    end)
  end

  defp from_home(c, function, args) do
    peer_call(c.peer_a, :erpc, :call, [c.node_b, TakeoverAuthority, function, args, 5_000])
  end
end
