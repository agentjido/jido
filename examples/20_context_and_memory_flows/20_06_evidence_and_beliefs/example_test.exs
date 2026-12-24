Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.ReleaseReview.EvidenceTest do
  use ExUnit.Case, async: true
  @moduletag :integration
  @moduletag :example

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

  test "a citation can only use the visible text of its named source" do
    prefix = "🔎 Report for Cafe\u0301: "
    quote = "Jose\u0301 ran the checks 👩🏽‍💻"
    shown = prefix <> quote
    records = Map.put(@facts, "log", shown <> ". Deployment complete")
    visible = Evidence.visible_sources(records, %{"log" => String.length(shown), "ci-7" => 100})
    assert visible == %{"log" => shown, "ci-7" => "Build passed"}

    claims = [
      %{speaker: "ops", source: "log", text: quote},
      %{speaker: "ops", source: "log", text: "Deployment complete"},
      %{speaker: "ops", source: "ops-2", text: "Rollback verified"},
      %{speaker: "ops", source: "log", text: "Build passed"}
    ]

    assert {:ok, state} = Evidence.review(visible, claims)
    assert state.evidence == visible
    assert state.beliefs == %{quote => "log"}
    assert state.unsupported == 3
    assert [accepted | rejected] = state.statements
    assert Enum.all?(rejected, &(not Map.has_key?(&1, :citation)))
    assert %{kind: :quote, byte_start: start, byte_length: length} = accepted.citation
    assert start == byte_size(prefix)
    assert length == byte_size(quote)
    assert binary_part(state.evidence[accepted.source], start, length) == quote
    assert binary_part(records[accepted.source], start, length) == quote
  end

  test "a valid citation cannot establish who held the badge" do
    entry = "Badge 7 opened the release room"
    records = %{"door" => entry}
    fact = %{speaker: "ops", source: "door", text: entry}

    guesses =
      for speaker <- ["ops", "build", "docs"] do
        %{speaker: speaker, source: "door", text: "Ada held badge 7", quote: entry}
      end

    assert {:ok, state} = Evidence.review(records, [fact | guesses])
    assert state.evidence == records
    assert state.beliefs == %{entry => "door"}
    assert state.unsupported == 3
    assert [logged | inferences] = state.statements
    assert logged.citation.kind == :quote
    assert Enum.map(inferences, & &1.citation.kind) == [:inference, :inference, :inference]
    assert Enum.all?(inferences, &(&1.quote == entry))
  end

  test "the panel computes its own citations and never accepts a blank or normalized substitute" do
    claim = %{speaker: "ops", source: "log", text: "Café"}
    shown = %{"log" => "Cafe\u0301 opened"}
    forged = Map.put(claim, :citation, %{kind: :quote, byte_start: 0, byte_length: 5})
    assert {:error, _} = Evidence.review(shown, [forged])

    assert {:ok, state} = Evidence.review(shown, [claim, %{claim | text: " "}])
    assert state.beliefs == %{}
    assert state.unsupported == 2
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
