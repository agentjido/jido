Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.BidRoundTest do
  use ExUnit.Case, async: true

  alias Jido.Examples.BidRound
  alias Jido.Persistence

  @moduletag :integration
  @moduletag :example

  test "a restored job rejects a lower duplicate and waits for a corrected final price" do
    assert {:ok, job, []} = BidRound.open("compile")
    assert BidRound.result(job) == {:waiting, ~w(ash birch cedar)}
    assert {:ok, job, []} = BidRound.bid(job, "ash", 8)
    assert {:ok, partial, []} = BidRound.bid(job, "cedar", 5)
    assert {:ok, saved} = Persistence.snapshot(partial)
    assert {:ok, restored} = Persistence.restore(saved)
    assert restored.state == partial.state
    assert {:error, :duplicate_sender} = BidRound.bid(restored, "ash", 1)
    assert {:error, %{details: %{reason: :negative_cost}}} = BidRound.bid(restored, "birch", -1)
    assert BidRound.result(restored) == {:waiting, ["birch"]}
    assert {:ok, complete, []} = BidRound.bid(restored, "birch", 5)
    assert complete.state.bids == %{"ash" => 8, "birch" => 5, "cedar" => 5}
    assert complete.state.membership.received == 3
    assert BidRound.result(complete) == {:winner, "birch", 5}
  end

  test "price takes priority over worker ID and ties do not depend on arrival order" do
    for {id, ash_price, winner} <- [{"cheaper", 4, "ash"}, {"tie", 8, "birch"}] do
      assert {:ok, job, []} = BidRound.open(id)
      assert {:ok, job, []} = BidRound.bid(job, "birch", 5)
      assert {:ok, job, []} = BidRound.bid(job, "cedar", 5)
      assert BidRound.result(job) == {:waiting, ["ash"]}
      assert {:ok, complete, []} = BidRound.bid(job, "ash", ash_price)
      assert BidRound.result(complete) == {:winner, winner, min(ash_price, 5)}
    end
  end
end
