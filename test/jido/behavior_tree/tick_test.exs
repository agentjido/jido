defmodule Jido.BehaviorTree.TickTest do
  use ExUnit.Case, async: true

  alias Jido.BehaviorTree.{Blackboard, Tick}

  describe "new/1" do
    test "creates tick with empty blackboard" do
      tick = Tick.new()
      assert %Tick{} = tick
      assert tick.sequence == 0
      assert Blackboard.empty?(tick.blackboard)
    end

    test "creates tick with provided blackboard" do
      bb = Blackboard.new(%{user_id: 123})
      tick = Tick.new(bb)
      assert tick.blackboard == bb
      assert tick.sequence == 0
    end
  end

  describe "new/3" do
    test "creates tick with all parameters" do
      bb = Blackboard.new(%{test: "data"})
      timestamp = DateTime.utc_now()
      sequence = 5

      tick = Tick.new(bb, timestamp, sequence)
      assert tick.blackboard == bb
      assert tick.timestamp == timestamp
      assert tick.sequence == sequence
    end
  end

  describe "update_blackboard/2" do
    test "updates the blackboard" do
      tick = Tick.new()
      new_bb = Blackboard.new(%{updated: true})
      updated_tick = Tick.update_blackboard(tick, new_bb)

      assert updated_tick.blackboard == new_bb
      assert updated_tick.sequence == tick.sequence
      assert updated_tick.timestamp == tick.timestamp
    end
  end

  describe "increment_sequence/1" do
    test "increments the sequence and preserves other fields" do
      bb = Blackboard.new(%{test: "data"})
      tick = Tick.new(bb)
      updated_tick = Tick.increment_sequence(tick)

      assert updated_tick.sequence == 1
      assert updated_tick.blackboard == bb
      assert updated_tick.timestamp == tick.timestamp
    end
  end

  test "put/3 changes the blackboard without resetting the tick" do
    tick = Tick.new(Blackboard.new(%{key: "value"}), DateTime.utc_now(), 5)
    assert Tick.get(tick, :key) == "value"
    assert Tick.get(tick, :missing, "default") == "default"

    updated = Tick.put(tick, :missing, "new")
    assert Tick.get(updated, :missing) == "new"
    assert updated.timestamp == tick.timestamp
    assert updated.sequence == tick.sequence
  end

  test "update/4 uses the initial value only for a missing key" do
    tick = Tick.new(Blackboard.new(%{counter: 5}))
    assert Tick.get(Tick.update(tick, :counter, 0, &(&1 + 1)), :counter) == 6
    assert Tick.get(Tick.update(tick, :missing, 0, &(&1 + 1)), :missing) == 1
  end

  test "elapsed time and timeouts use milliseconds since the tick timestamp" do
    earlier = DateTime.add(DateTime.utc_now(), -2, :second)
    tick = Tick.new(Blackboard.new(), earlier, 0)
    assert Tick.elapsed_time(tick) >= 2_000
    assert Tick.timed_out?(tick, 1_000)
    refute Tick.timed_out?(tick, 10_000)
  end
end
