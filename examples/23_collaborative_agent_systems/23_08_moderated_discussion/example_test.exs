Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.ReleaseReview.ModeratorTest do
  use ExUnit.Case, async: true
  @moduletag :integration
  @moduletag :example

  alias Jido.Examples.ReleaseReview.Moderator

  test "only the requested reviewer can reply and each person has a speaking limit" do
    requests = [
      %{id: "q", speaker: "ops", text: "Ready?", ask: "build"},
      %{id: "q", speaker: "ops", text: "Ready?", ask: "build"},
      %{id: "wrong", speaker: "docs", text: "Maybe", reply_to: "q"},
      %{id: "a", speaker: "build", text: "Build passed", reply_to: "q"},
      %{id: "again", speaker: "ops", text: "One more thing"}
    ]

    assert {:ok, board} = Moderator.moderate(requests, per_speaker: 1)
    assert board.outcome == :quorum
    assert Enum.map(board.statements, & &1.id) == ["q", "a"]
    assert board.rejected == [:duplicate, :not_invited, :speaker_limit]
    assert board.attempts == 5
  end

  test "silence still spends attempts and stops an unbounded source" do
    silence = Stream.repeatedly(fn -> %{id: "skip", speaker: "ops", text: "  "} end)
    assert {:ok, board} = Moderator.moderate(silence, attempts: 3)
    assert board.outcome == :no_quorum
    assert board.attempts == 3
    assert board.rejected == [:silent, :silent, :silent]
    assert board.statements == []
  end

  test "two statements by the same speaker do not establish a quorum" do
    inputs = for id <- ["one", "two"], do: %{id: id, speaker: "ops", text: id}
    assert {:ok, %{outcome: :no_quorum, attempts: 2}} = Moderator.moderate(inputs)
  end
end
