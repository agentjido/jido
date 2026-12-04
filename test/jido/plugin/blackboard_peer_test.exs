defmodule Jido.Plugin.BlackboardPeerTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  alias Jido.{Agent, Blackboard}
  alias Jido.Plugin.Blackboard.Server
  alias Jido.Test.AgentServer.Assertions
  alias Jido.Test.AgentServer.RuntimeFixtures.RuntimeAgent

  @board "inventory"

  setup c do
    definition =
      Agent.define!(%{
        name: "inventory_owner",
        module: RuntimeAgent,
        plugins: [
          %{id: Server.id(), provider: Server, vsn: Server.vsn(), data: %{name: @board, initial: %{"bin" => 1}}}
        ]
      })

    owner = Agent.instantiate!(definition, id: "inventory")
    assert {:ok, _server} = peer_call(c.peer_a, Assertions, :start_agent, [c.jido, owner])
    %{target: {c.node_a, c.jido}}
  end

  test "a caller on another node uses the selected owner and its revision", c do
    assert {:error, :unavailable} = peer_call(c.peer_b, Blackboard, :read, [c.jido, @board])

    assert {:ok, %{values: %{"bin" => 1}, revision: revision}} =
             peer_call(c.peer_b, Blackboard, :read, [c.target, @board])

    assert {:ok, %{values: %{"bin" => 2}} = changed} =
             peer_call(c.peer_b, Blackboard, :patch, [c.target, @board, revision, %{"bin" => 2}])

    assert {:error, :conflict} =
             peer_call(c.peer_b, Blackboard, :patch, [c.target, @board, revision, %{"bin" => 3}])

    assert {:ok, ^changed} = peer_call(c.peer_a, Blackboard, :read, [c.target, @board])
  end

  test "a lost patch reply is indeterminate and a new read reconciles it", c do
    {board, patch, revision} = pending_patch(c)
    cookie = peer_call(c.peer_a, Node, :get_cookie, [])

    try do
      assert true = peer_call(c.peer_a, Node, :set_cookie, [c.node_b, :blocked_from_a])
      assert true = peer_call(c.peer_b, Node, :set_cookie, [c.node_a, :blocked_from_b])
      assert true = peer_call(c.peer_b, Node, :disconnect, [c.node_a])

      assert {:error, :indeterminate} = Task.await(patch)
      assert {:error, :unavailable} = peer_call(c.peer_b, Blackboard, :read, [c.target, @board])
    after
      :ok = peer_call(c.peer_a, :sys, :resume, [board])
      true = peer_call(c.peer_a, Node, :set_cookie, [c.node_b, cookie])
      true = peer_call(c.peer_b, Node, :set_cookie, [c.node_a, cookie])
      true = peer_call(c.peer_b, Node, :connect, [c.node_a])
    end

    assert {:ok, %{values: %{"bin" => 2}, revision: updated}} =
             peer_call(c.peer_b, Blackboard, :read, [c.target, @board])

    refute updated == revision

    assert {:error, :conflict} =
             peer_call(c.peer_b, Blackboard, :patch, [c.target, @board, revision, %{"bin" => 2}])
  end

  test "a board exit during a remote patch is indeterminate", c do
    {board, patch, _revision} = pending_patch(c)

    assert true = peer_call(c.peer_a, Process, :exit, [board, :kill])
    assert {:error, :indeterminate} = Task.await(patch)
    assert c.node_a in peer_call(c.peer_b, Node, :list, [])
  end

  defp pending_patch(c) do
    assert {:ok, %{revision: revision}} = peer_call(c.peer_b, Blackboard, :read, [c.target, @board])
    assert [{board, _}] = peer_call(c.peer_a, Registry, :lookup, [Jido.Blackboard.Registry, {c.jido, @board}])
    assert :ok = peer_call(c.peer_a, :sys, :suspend, [board])

    patch =
      Task.async(fn ->
        peer_call(c.peer_b, Blackboard, :patch, [c.target, @board, revision, %{"bin" => 2}, [], 5_000])
      end)

    peer_eventually(fn ->
      {:messages, messages} = peer_call(c.peer_a, Process, :info, [board, :messages])
      Enum.any?(messages, &match?({:"$gen_call", _, {:patch, ^revision, _, _}}, &1))
    end)

    {board, patch, revision}
  end
end
