Code.require_file("../support/scripted_inference_client.ex", __DIR__)
Code.require_file("../support/resilient_agent.ex", __DIR__)
Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.ModelResilience.SharedBudgetTest do
  use ExUnit.Case, async: true
  @moduletag :integration

  alias Jido.Examples.ModelResilience.SharedBudget

  test "an Agent that requires the Plugin cannot run without its allowance" do
    alias SharedBudget.ResilientAgent
    agent = ResilientAgent.instantiate!(id: "required")
    signal = ResilientAgent.request_signal!(%{input: "Vote"})
    assert {:ok, _, [%Jido.Agent.Directive.Reply{signal: reply}]} = ResilientAgent.cmd(agent, signal)
    assert %{status: :blocked, reason_code: :limits, model_calls: 0} = reply.data
  end

  test "two independent request limits do not reserve the last shared call" do
    requests = for id <- ["a", "b"], do: %{id: id, request: %{input: "Vote", limits: %{model_calls: 1}}}
    assert {{:ok, %{reviews: reviews}}, report} = SharedBudget.run(requests, model_calls: 1)
    assert report.model_calls == 1
    assert report.stop_reason == :model_calls

    assert [%{status: :blocked, reason_code: :limits, model_calls: 0}, %{status: :completed, model_calls: 1}] =
             Enum.sort_by(reviews, & &1.status)
  end

  test "compare update frequencies for the same two reviewers" do
    for {frequency, total} <- [per_statement: 8, per_round: 6] do
      requests = SharedBudget.schedule(["a", "b"], frequency)
      assert {{:ok, %{reviews: reviews}}, report} = SharedBudget.run(requests, model_calls: 8)
      assert Enum.all?(reviews, &(&1.status == :completed))
      assert report.model_calls == total
      assert report.usage.total_tokens == 12 * total
      assert report.stop_reason == nil
    end
  end

  test "a retry and an output repair each need another permit" do
    for model <- ["offline:truncated", "offline:primary-outage"] do
      requests = [%{id: "check", request: %{input: "Review", model: model}}]

      assert {{:ok, %{reviews: [review]}}, report} = SharedBudget.run(requests, model_calls: 2)
      assert review.model_calls == report.model_calls
      assert report.model_calls == 2
      assert review.retries == 1

      assert {{:ok, %{reviews: [stopped]}}, report} = SharedBudget.run(requests, model_calls: 1)
      assert stopped.status == :blocked
      assert stopped.reason_code == :limits
      assert report.stop_reason == :model_calls
      assert report.model_calls == 1
    end
  end

  test "a stricter request limit prevents repair before the run runs out" do
    request = %{input: "Review", model: "offline:truncated", limits: %{model_calls: 1}}
    assert {{:ok, %{reviews: [review]}}, report} = SharedBudget.run([%{id: "test", request: request}], model_calls: 4)
    assert review.status == :blocked
    assert report.model_calls == 1
    assert report.stop_reason == nil
  end
end
