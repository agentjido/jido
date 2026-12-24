Code.require_file("example.ex", __DIR__)
Code.require_file("between_speakers.ex", __DIR__)

defmodule Jido.Examples.ReleaseReview.BetweenSpeakersTest do
  use ExUnit.Case, async: true
  @moduletag :integration
  @moduletag :example

  alias Jido.Examples.ReleaseReview.{BetweenSpeakers, Panel}

  test "the next speaker reads the updated roster and everyone receives the reply" do
    agents = [Panel.seat("ops"), Panel.seat("build")]
    assert {:ok, board} = BetweenSpeakers.run(agents)

    assert board.statements == [
             %{speaker: "ops", rollback: :requested},
             %{speaker: "build", rollback: :confirmed}
           ]

    assert Enum.all?(board.roster, fn {_, agent} -> agent.state.rollback == :confirmed end)
    assert Enum.all?(agents, &(&1.state.rollback == :unknown))
    refute Enum.any?(board.statements, &Map.has_key?(&1, :choice))
  end

  test "a pass adds no statement and does not change the next reviewer's belief" do
    agents = [Panel.seat("ops", pass: true), Panel.seat("build")]
    assert {:ok, board} = BetweenSpeakers.run(agents)
    assert board.statements == [%{speaker: "build", rollback: :requested}]
    assert board.roster["ops"].state.rollback == :requested
    assert {:ok, silent} = BetweenSpeakers.run([Panel.seat("ops", pass: true)])
    assert silent.statements == []
    assert silent.roster["ops"].state.rollback == :unknown
  end

  defmodule HeldVote do
    use Jido.Action, name: "held_release_vote", schema: Jido.Joi.object(%{id: Jido.Joi.string(), board: Jido.Joi.map()})

    @impl true
    def run(%{id: id} = params, %{observer: observer}) do
      send(observer, {:voting, id, self()})

      receive do
        :vote -> Jido.Exec.run(Panel.Vote, params)
      after
        5_000 -> {:error, Jido.Error.execution_error("vote barrier expired")}
      end
    end
  end

  test "the second ballot finishes first and remains with its author" do
    panel = [Panel.seat("ops", approve_after: 2), Panel.seat("build")]
    observer = self()
    task = Task.async(fn -> BetweenSpeakers.run(panel, HeldVote, %{observer: observer}) end)

    assert_receive {:voting, "ops", ops}, 3_000
    assert_receive {:voting, "build", build}, 3_000
    monitor = Process.monitor(build)
    send(build, :vote)
    assert_receive {:DOWN, ^monitor, :process, ^build, :normal}, 3_000
    send(ops, :vote)
    assert {:ok, board} = Task.await(task)
    assert board.ballots == %{"ops" => :defer, "build" => :approve}
    assert board.roster["ops"].state.votes == [:defer]
    assert board.roster["build"].state.votes == [:approve]
    refute Map.has_key?(board.roster["ops"].state, :observer)
    assert board.outcome == :no_consensus
  end
end
