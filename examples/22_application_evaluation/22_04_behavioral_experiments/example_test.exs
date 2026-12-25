Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.ReleaseReview.ExperimentTest do
  use ExUnit.Case, async: true
  @moduletag :integration
  @moduletag :example
  alias Jido.Examples.ReleaseReview.Experiment

  test "move the warning first without changing the reviewers or the model" do
    assert {:ok, {:ok, control}, _} = Experiment.record()
    assert control == %{vote_changes: 2, unsupported_claims: 0, converged: true, model_calls: 2}
    assert {:ok, {:ok, variant}, _} = Experiment.record(order: :warning_first)
    assert variant == %{control | vote_changes: 0}
  end

  test "change only the operations profile, then only the model" do
    assert {:ok, {:ok, control}, _} = Experiment.record()
    assert {:ok, {:ok, cautious}, _} = Experiment.record(ops: :cautious)
    assert cautious == %{control | vote_changes: 1, converged: false}
    assert {:ok, {:ok, careless}, _} = Experiment.record(model: "offline:invent")
    assert careless == %{control | unsupported_claims: 2}
  end

  test "replay accepts the original review and rejects a change to any one input" do
    assert {:ok, {:ok, metrics}, recording} = Experiment.record()
    saved = recording |> Jason.encode!() |> Jason.decode!()
    assert {:ok, {:ok, ^metrics}} = Experiment.replay(saved)
    assert {:error, {:request_mismatch, [:messages]}} = Experiment.replay(saved, order: :warning_first)
    assert {:error, {:request_mismatch, [:messages]}} = Experiment.replay(saved, ops: :cautious)
    assert {:error, {:request_mismatch, [:model]}} = Experiment.replay(saved, model: "offline:invent")
  end
end
