Code.require_file("../../support/scripted_object.ex", __DIR__)
Code.require_file("example.ex", __DIR__)
Code.require_file("decision_trace.ex", __DIR__)

defmodule Jido.Examples.ReleaseReview.DecisionTraceTest do
  use ExUnit.Case, async: true
  @moduletag :integration
  @moduletag :example

  alias Jido.Examples.ReleaseReview.{DecisionTrace, LocalVote}
  alias Jido.Examples.Support.ScriptedObject

  test "three contexts reach the two-call limit with unknown or measured zero usage" do
    for {usage, tokens, cost} <- [
          {nil, :unknown, :unknown},
          {%{input_tokens: 1}, :unknown, :unknown},
          {%{input_tokens: 0, output_tokens: 0, total_cost: 0}, 0, 0},
          {%{input_tokens: 2, output_tokens: 1}, 6, :unknown},
          {%{total_cost: 0.01}, :unknown, 0.02}
        ] do
      answer = %{object: %{"vote" => "undecided"}}
      reply = if usage, do: Map.put(answer, :usage, usage), else: answer

      {trace, calls} =
        ScriptedObject.run([{:ok, reply}, {:ok, reply}], fn generate ->
          DecisionTrace.budget("Private rollout notes", generate)
        end)

      assert trace.preparations == 3
      assert trace.provider_attempts == 2
      assert trace.provider_attempts == length(calls)
      assert trace.outcomes == [:voted, :voted, :budget]
      assert trace.stop_reason == :model_calls
      assert trace.total_tokens == tokens
      assert trace.total_cost == cost
      refute inspect(trace) =~ "Private rollout notes"
      refute inspect(trace) =~ "undecided"
    end
  end

  test "the Signal produces a candidate ballot and usage while the span excludes the prompt" do
    config =
      LocalVote.offline(fn _, _, _, _ ->
        {:ok, %{object: %{"vote" => "defer"}, usage: %{input_tokens: 4, output_tokens: 2}}}
      end)

    assert %{
             signal: "release.decide",
             decision: {:ok, %{vote: "defer", usage: %{total_tokens: 6}}},
             attempts: [start, %{event: :composed}, stop] = attempts
           } =
             DecisionTrace.review("private rollback details", config)

    assert %{event: :start, node_path: ["vote"], attempt_id: id} = start
    assert %{event: :stop, outcome: :ok, attempt_id: ^id} = stop
    refute inspect(attempts) =~ "private rollback details"
    refute inspect(attempts) =~ "defer"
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

    assert %{decision: {:error, :timeout}, attempts: [_, %{event: :composed}, %{event: :stop, outcome: :error}]} =
             DecisionTrace.review("Review", config)

    assert_receive {:attached, id, table}
    refute Enum.any?(:telemetry.list_handlers([]), &(&1.id == id))
    assert :ets.info(table) == :undefined
  end
end
