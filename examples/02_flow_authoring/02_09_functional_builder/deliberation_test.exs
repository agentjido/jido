Code.require_file("deliberation.ex", __DIR__)

defmodule Jido.Examples.DeliberationTest do
  use ExUnit.Case, async: true
  @moduletag :integration
  @moduletag :example

  @lee %{id: "Lee", finding: "fast", requires: "accessible"}
  @sam %{id: "Sam", finding: "accessible", requires: "fast"}

  setup do
    {:ok, flow} = Jido.Examples.Deliberation.build()
    %{flow: flow}
  end

  test "jurors can use each other's findings and keep their input order", %{flow: flow} do
    assert {:ok,
            %{
              "discussion" => %{effective: []},
              "beliefs" => %{effective: ["discussion"]},
              "votes" => %{effective: ["beliefs", "discussion"]},
              "consensus" => %{effective: ["votes"]}
            }} = Jido.Flow.dependencies(flow)

    assert {:ok, %{decision: :approved, votes: [%{id: "Lee", vote: :approve}, %{id: "Sam", vote: :approve}]}} =
             Jido.Exec.run(flow, %{jurors: [@lee, @sam]})
  end

  test "a shared blocker overrides each juror's satisfied requirement", %{flow: flow} do
    blocker = %{id: "Kim", finding: "blocked", requires: "fast"}
    assert {:ok, %{decision: :no_consensus, votes: votes}} = Jido.Exec.run(flow, %{jurors: [@lee, @sam, blocker]})
    assert Enum.map(votes, & &1.vote) == [:undecided, :undecided, :undecided]
  end

  test "a missing finding leaves a juror undecided", %{flow: flow} do
    assert {:ok, %{decision: :no_consensus, votes: [%{id: "Lee", vote: :undecided}]}} =
             Jido.Exec.run(flow, %{jurors: [@lee]})
  end

  test "the input schema limits each round to one through twelve jurors", %{flow: flow} do
    assert {:ok, %{decision: :approved}} = Jido.Exec.run(flow, %{jurors: List.duplicate(@sam, 11) ++ [@lee]})

    for invalid <- [[], List.duplicate(@lee, 13)] do
      assert {:error, %Jido.Error.ValidationError{}} = Jido.Exec.run(flow, %{jurors: invalid})
    end
  end
end
