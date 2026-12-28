defmodule Jido.BehaviorTree.BlackboardTest do
  use ExUnit.Case, async: true

  alias Jido.BehaviorTree.Blackboard

  test "an empty blackboard has no entries and uses the caller's default" do
    board = Blackboard.new()
    assert Blackboard.empty?(board)
    assert Blackboard.size(board) == 0
    assert Blackboard.keys(board) == []
    assert Blackboard.values(board) == []
    assert Blackboard.to_map(board) == %{}
    refute Blackboard.has_key?(board, :user_id)
    assert Blackboard.get(board, :user_id) == nil
    assert Blackboard.get(board, :user_id, :guest) == :guest
  end

  test "initial data is available by key and as a map" do
    data = %{a: 1, b: 2, c: 3}
    board = Blackboard.new(data)
    refute Blackboard.empty?(board)
    assert Blackboard.size(board) == 3
    assert Blackboard.has_key?(board, :b)
    assert Blackboard.get(board, :b) == 2
    assert Enum.sort(Blackboard.keys(board)) == [:a, :b, :c]
    assert Enum.sort(Blackboard.values(board)) == [1, 2, 3]
    assert Blackboard.to_map(board) == data
  end

  test "put inserts and replaces a key, and delete leaves other entries alone" do
    board = Blackboard.new(%{other: :keep}) |> Blackboard.put(:key, :old)
    assert Blackboard.get(board, :key) == :old
    updated = Blackboard.put(board, :key, :new)
    assert Blackboard.get(updated, :key) == :new
    assert Blackboard.delete(updated, :missing) == updated
    assert Blackboard.delete(updated, :key) == Blackboard.new(%{other: :keep})
  end

  test "update applies the function to the stored value or the supplied initial value" do
    board = Blackboard.new(%{counter: 5})
    assert Blackboard.to_map(Blackboard.update(board, :counter, 0, &(&1 + 1))) == %{counter: 6}
    assert Blackboard.to_map(Blackboard.update(board, :missing, 0, &(&1 + 1))) == %{counter: 5, missing: 1}
  end

  test "merge gives the incoming blackboard or map precedence" do
    board = Blackboard.new(%{a: 1, b: 2})
    data = %{b: 3, c: 4}

    for incoming <- [Blackboard.new(data), data] do
      assert Blackboard.to_map(Blackboard.merge(board, incoming)) == %{a: 1, b: 3, c: 4}
    end
  end
end
