Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.ReleaseGateTest do
  use ExUnit.Case, async: true

  alias Jido.{Agent, Persistence}
  alias Jido.Examples.ReleaseGate

  @moduletag :integration
  @moduletag :example

  test "a missing report keeps the barrier open and each round gets one decision" do
    assert {:ok, gate, []} = ReleaseGate.open_next(ReleaseGate.new!("package"), %{})
    assert {:ok, gate, []} = ReleaseGate.report(gate, 1, "build", :passed)
    assert :no_release = ReleaseGate.record(gate, %{})
    assert {:error, :awaiting_receipts} = ReleaseGate.open_next(gate, %{})
    assert {:error, :duplicate_sender} = ReleaseGate.report(gate, 1, "build", :failed)

    assert {:ok, gate, []} = ReleaseGate.report(gate, 1, "test", :failed)
    assert gate.state.checks == %{"build" => :passed, "test" => :failed}
    assert {:recorded, {"package", 1}, receipts} = ReleaseGate.record(gate, %{})
    assert receipts == %{{"package", 1} => :hold}

    assert {:ok, gate, []} = ReleaseGate.open_next(gate, receipts)
    assert gate.state.checks == %{}
    assert {:error, :stale_round} = ReleaseGate.report(gate, 1, "test", :passed)
    assert {:ok, gate, []} = ReleaseGate.report(gate, 2, "test", :passed)
    assert :no_release = ReleaseGate.record(gate, receipts)
    assert {:ok, gate, []} = ReleaseGate.report(gate, 2, "build", :passed)
    assert {:error, :release_not_recorded} = ReleaseGate.open_next(gate, receipts)
    assert {:recorded, {"package", 2}, receipts} = ReleaseGate.record(gate, receipts)
    assert receipts == %{{"package", 1} => :hold, {"package", 2} => :publish}
  end

  test "the host recovers the release key and checks its own receipt before advancing" do
    assert {:ok, gate, []} = ReleaseGate.open_next(ReleaseGate.new!("release"), %{})
    assert {:ok, gate, []} = ReleaseGate.report(gate, 1, "build", :passed)
    assert {:ok, gate, []} = ReleaseGate.report(gate, 1, "test", :passed)
    assert {:ok, saved} = Persistence.snapshot(gate)
    assert {:ok, restored} = Persistence.restore(saved)
    assert restored.state == gate.state
    assert ReleaseGate.release_key(restored) == {"release", 1}
    assert {:error, :release_not_recorded} = ReleaseGate.open_next(restored, %{})
    assert {:error, :release_not_recorded} = ReleaseGate.open_next(restored, %{{"other", 1} => :publish})

    # A direct open bypasses the host. Membership sees both reports and allows it.
    signal = ReleaseGate.open_signal!(%{swarm_id: "release", round: 2})
    assert {:ok, bypassed, []} = Agent.cmd(restored, signal)
    assert ReleaseGate.release_key(bypassed) == nil

    assert {:recorded, key, receipts} = ReleaseGate.record(restored, %{})
    assert receipts == %{{"release", 1} => :publish}
    assert {:ok, replay} = Persistence.restore(saved)
    assert {:already_recorded, ^key, ^receipts} = ReleaseGate.record(replay, receipts)
    assert {:ok, next, []} = ReleaseGate.open_next(replay, receipts)
    assert next.state.membership.sent == 2
  end
end
