Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.ReleaseReview.PanelTest do
  use ExUnit.Case, async: true
  @moduletag :integration
  @moduletag :example

  alias Jido.Examples.ReleaseReview.Panel

  test "agreement stops after one ordered discussion" do
    agents = [Panel.seat("ops"), Panel.seat("build")]
    assert {:ok, %{outcome: {:agreed, :approve}, round: 1} = final} = Panel.run(agents)
    assert Enum.map(final.statements, & &1.speaker) == ["ops", "build"]
    assert final.roster["build"].state.heard == 2
    assert hd(agents).state.votes == []
  end

  test "the second round uses the updated Agents and both see the same record" do
    agents = [Panel.seat("ops", approve_after: 2), Panel.seat("build")]
    assert {:ok, %{outcome: {:agreed, :approve}, round: 2} = final} = Panel.run(agents)
    assert final.roster["ops"].state.votes == [:defer, :approve]
    assert final.roster["build"].state.votes == [:approve, :approve]
    assert final.roster["ops"].state.heard == 4
    assert final.roster["build"].state.heard == 4
  end

  test "a split at the limit differs from an incomplete vote" do
    ops = Panel.seat("ops", approve_after: 4)
    assert {:ok, %{outcome: :no_consensus, round: 2, missing: []}} = Panel.run([ops, Panel.seat("build")], 2)
    unavailable = Panel.seat("build", available: false)
    assert {:ok, %{outcome: :incomplete, round: 1, missing: ["build"]} = result} = Panel.run([ops, unavailable])
    assert result.ballots == %{"ops" => :defer}
    assert result.roster["build"].state.votes == []
  end

  test "an empty panel or duplicate ID cannot reach a verdict" do
    assert {:error, :invalid_panel} = Panel.run([])
    assert {:error, :invalid_panel} = Panel.run(for i <- 1..13, do: Panel.seat("r#{i}"))
    assert {:error, :invalid_panel} = Panel.run([Panel.seat("ops"), Panel.seat("ops")])
  end
end
