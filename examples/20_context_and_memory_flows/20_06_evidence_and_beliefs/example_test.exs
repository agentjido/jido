Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.ReleaseReview.EvidenceTest do
  use ExUnit.Case, async: true
  @moduletag :integration

  alias Jido.Examples.ReleaseReview.Evidence

  @facts %{"ci-7" => "Build passed", "ops-2" => "Rollback verified"}

  test "a verified source changes a belief and keeps its origin" do
    claims = [
      %{speaker: "ops", text: "Build passed", source: "ci-7"},
      %{speaker: "build", text: "Rollback verified", source: "ops-2"}
    ]

    assert {:ok, state} = Evidence.review(@facts, claims)
    assert state.evidence == @facts
    assert state.beliefs == %{"Build passed" => "ci-7", "Rollback verified" => "ops-2"}
    assert state.unsupported == 0
  end

  test "repetition, unknown sources and a false quotation cannot create evidence" do
    claims =
      for {speaker, source} <- [{"ops", "missing"}, {"docs", "missing"}, {"build", "ci-7"}] do
        %{speaker: speaker, text: "All customers approved", source: source}
      end

    assert {:ok, state} = Evidence.review(@facts, claims)
    assert state.evidence == @facts
    assert state.statements == claims
    assert state.unsupported == 3
    assert state.beliefs == %{}
  end
end
