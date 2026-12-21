Code.require_file("example.ex", __DIR__)
Code.require_file("decision_trace.ex", __DIR__)

defmodule Jido.Examples.ReleaseReview.DecisionTraceTest do
  use ExUnit.Case, async: true
  @moduletag :integration

  alias Jido.Examples.ReleaseReview.{DecisionTrace, LocalVote}

  test "the Signal produces a candidate ballot and usage while the span excludes the prompt" do
    config =
      LocalVote.offline(fn _, _, _, _ ->
        {:ok, %{object: %{"vote" => "defer"}, usage: %{input_tokens: 4, output_tokens: 2}}}
      end)

    assert %{
             signal: "release.decide",
             decision: {:ok, %{vote: "defer", usage: %{total_tokens: 6}}},
             attempts: [start, stop]
           } =
             DecisionTrace.review("private rollback details", config)

    assert %{event: :start, node_path: ["vote"], attempt_id: id} = start
    assert %{event: :stop, outcome: :ok, attempt_id: ^id} = stop
    refute inspect([start, stop]) =~ "private rollback details"
    refute inspect([start, stop]) =~ "defer"
  end

  test "a timeout ends the attempt and supplies no vote" do
    parent = self()

    config =
      LocalVote.offline(fn _, _, _, _ ->
        for %{id: {DecisionTrace, _} = id, config: {_, table}} <- :telemetry.list_handlers([:jido, :action, :start]) do
          send(parent, {:attached, id, table})
        end

        {:error, :timeout}
      end)

    assert %{decision: {:error, :timeout}, attempts: [_, %{event: :stop, outcome: :error}]} =
             DecisionTrace.review("Review", config)

    assert_receive {:attached, id, table}
    refute Enum.any?(:telemetry.list_handlers([]), &(&1.id == id))
    assert :ets.info(table) == :undefined
  end
end
