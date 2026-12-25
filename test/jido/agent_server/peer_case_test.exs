defmodule Jido.Test.AgentServer.PeerCaseTest do
  use Jido.Test.AgentServer.PeerCase, async: false

  setup_all do
    existing = controllers()
    on_exit(fn -> assert MapSet.difference(controllers(), existing) == MapSet.new() end)
    %{existing: existing}
  end

  test "setup starts only the peers tracked for cleanup", %{existing: existing, peers: peers} do
    assert MapSet.difference(controllers(), existing) == MapSet.new(peers, &elem(&1, 0))
  end

  # PeerCase leaves the test node unnamed. The local peer controllers are
  # visible even when the new nodes do not connect to the test node.
  defp controllers do
    for pid <- Process.list(),
        match?({:peer, :init, _}, :proc_lib.translate_initial_call(pid)),
        into: MapSet.new(),
        do: pid
  end
end
