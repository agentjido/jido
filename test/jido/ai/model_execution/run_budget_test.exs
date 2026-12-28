defmodule Jido.AI.ModelExecution.RunBudgetTest do
  use Covenant.Case, component: "jido.ai.structured_calls", async: true
  @moduletag obligation: "jido.ai.structured_calls.I2"

  alias Jido.AI
  alias Jido.Joi
  alias Jido.Plugin.InferenceBudget, as: Budget

  @vote Joi.object(%{vote: Joi.enum(["approve", "defer"])})
  @usage %{input_tokens: 3, output_tokens: 2, total_tokens: 5, total_cost: 0.01}

  test "abandoned calls release every permit and retain unknown spend" do
    for {limit, reason} <- [{:total_tokens, :usage_unavailable}, {:total_cost, :cost_unavailable}],
        {count, next_call?} <- [{1, true}, {1, false}, {2, true}, {2, false}] do
      {_, report} =
        Budget.with_run([{limit, 10}], fn context ->
          tasks = for _ <- 1..count, do: pending_vote(context)
          Enum.each(tasks, &Task.shutdown(&1, :brutal_kill))
          if next_call?, do: assert({:error, {:budget, ^reason}} = vote(context, &blocked/1))
        end)

      assert report.stop_reason == reason
      assert report.in_flight == 0
      assert report.model_calls == count
      assert report.unpriced_calls == count
      assert report.unmetered_calls == count
    end
  end

  test "closing a scope does not send an EXIT to a trapping host" do
    Process.flag(:trap_exit, true)
    {owner, _} = Budget.with_run([], & &1.jido_ai_budget)

    {budget, recording} =
      catch_throw(
        Budget.with_run([], fn context ->
          Jido.Plugin.InferenceRecording.record(&throw({context.jido_ai_budget, &1}))
        end)
      )

    for pid <- [owner, budget, recording] do
      refute Process.alive?(pid)
      refute_received {:EXIT, ^pid, _}
    end
  end

  test "one concurrent caller can claim the last attempt and no client runs under the lock" do
    {first, report} =
      Budget.with_run([model_calls: 1], fn context ->
        task = pending_vote(context)
        assert {:error, {:budget, :model_calls}} = vote(context, &blocked/1)
        send(task.pid, :finish)
        Task.await(task)
      end)

    assert {:ok, %{object: %{vote: "defer"}}} = first
    assert %{model_calls: 1, in_flight: 0, stop_reason: :model_calls, usage: %{total_tokens: 5}} = report
  end

  test "a failed or malformed attempt counts and does not become a vote" do
    {_, report} =
      Budget.with_run([model_calls: 2], fn context ->
        assert {:error, :timeout} = vote(context, fn _ -> {:error, :timeout} end)
        assert {:error, _} = vote(context, fn _ -> {:ok, %{object: %{}, usage: @usage}} end)
        assert {:error, {:budget, :model_calls}} = vote(context, &blocked/1)
      end)

    assert %{model_calls: 2, usage: %{total_cost: 0.01}} = report
  end

  test "a client exception, throw or exit releases its permit and counts exactly once" do
    {_, report} =
      Budget.with_run([model_calls: 3], fn context ->
        assert_raise RuntimeError, "failed", fn -> vote(context, fn _ -> raise "failed" end) end
        assert catch_throw(vote(context, fn _ -> throw(:cancelled) end)) == :cancelled
        assert catch_exit(vote(context, fn _ -> exit(:closed) end)) == :closed
        assert {:error, {:budget, :model_calls}} = vote(context, &blocked/1)
      end)

    assert %{model_calls: 3, in_flight: 0, unmetered_calls: 3, unpriced_calls: 3} = report
  end

  test "token and cost limits use the sum of completed calls and identify the limit" do
    for {key, maximum} <- [input_tokens: 6, output_tokens: 4, total_tokens: 10, total_cost: 0.02] do
      {_, report} =
        Budget.with_run([{key, maximum}], fn context ->
          assert {:ok, _} = vote(context)
          assert {:ok, _} = vote(context)
          assert {:error, {:budget, ^key}} = vote(context, &blocked/1)
        end)

      assert report.model_calls == 2
      assert report.usage.total_tokens == 10
      assert report.stop_reason == key
    end
  end

  test "unknown cost stops paid work but a reported zero is valid" do
    for {initial, invalid} <- [
          {0, Map.delete(@usage, :total_cost)},
          {0.01, %{@usage | total_cost: -1}},
          {0.01, %{@usage | total_cost: "free"}}
        ] do
      {_, report} =
        Budget.with_run([total_cost: 0.25], fn context ->
          assert {:ok, _} = vote(context, fn _ -> success(%{@usage | total_cost: initial}) end)
          assert {:ok, _} = vote(context, fn _ -> success(invalid) end)
          assert {:error, {:budget, :cost_unavailable}} = vote(context, &blocked/1)
        end)

      assert report.model_calls == 2
      assert report.unpriced_calls == 1
      assert report.usage.total_cost == initial
    end
  end

  test "reporting flags cannot replace a missing counter, but measured zero is valid" do
    flags = %{usage_reported: %{input: true, output: true}}

    for {limit, missing} <- [
          input_tokens: %{output_tokens: 2},
          input_tokens: flags,
          output_tokens: flags,
          total_tokens: flags
        ] do
      {_, report} =
        Budget.with_run([{limit, 10}], fn context ->
          assert {:ok, _} = vote(context, fn _ -> success(%{input_tokens: 0, output_tokens: 0}) end)
          assert {:ok, _} = vote(context, fn _ -> success(missing) end)
          assert {:error, {:budget, :usage_unavailable}} = vote(context, &blocked/1)
        end)

      assert report.unmetered_calls == 1
    end
  end

  test "invalid totals cannot refund earlier work or admit another call" do
    for invalid <- [
          %{@usage | total_tokens: -1},
          %{@usage | total_tokens: 0},
          %{input_tokens: 3, output_tokens: 2, tool_use_input_tokens: "unknown"}
        ] do
      {_, report} =
        Budget.with_run([total_tokens: 20], fn context ->
          assert {:ok, _} = vote(context)
          assert {:ok, _} = vote(context, fn _ -> success(invalid) end)
          assert {:error, {:budget, :usage_unavailable}} = vote(context, &blocked/1)
        end)

      assert report.model_calls == 2
      assert report.unmetered_calls == 1
      assert report.usage.total_tokens >= 5
    end
  end

  test "invalid cache groups cannot subtract a previous write" do
    {_, report} =
      Budget.with_run([], fn context ->
        for count <- [4, -3] do
          usage = Map.put(@usage, :cache_write_tokens_by_ttl, %{"5m" => count})
          assert {:ok, _} = vote(context, fn _ -> success(usage) end)
        end
      end)

    assert report.usage.cache_write_tokens_by_ttl == %{"5m" => 4}
  end

  test "a total alone can be reported as an integer string but a partial count is insufficient" do
    for {usage, reason} <- [
          {%{"total_tokens" => "5"}, :total_tokens},
          {%{totalTokenCount: 5}, :total_tokens},
          {ReqLLM.Usage.normalize(%{output_tokens: 5}), :usage_unavailable},
          {%{input_tokens: 5}, :usage_unavailable}
        ] do
      Budget.with_run([total_tokens: 5], fn context ->
        assert {:ok, _} = vote(context, fn _ -> success(usage) end)
        assert {:error, {:budget, ^reason}} = vote(context, &blocked/1)
      end)
    end
  end

  test "in-flight calls can cross a token limit and both charges remain visible" do
    {_, report} =
      Budget.with_run([total_tokens: 5], fn context ->
        tasks = for _ <- 1..2, do: pending_vote(context)
        Enum.each(tasks, &send(&1.pid, :finish))
        assert [{:ok, _}, {:ok, _}] = Task.await_many(tasks)
        assert {:error, {:budget, :total_tokens}} = vote(context, &blocked/1)
      end)

    assert report.usage.total_tokens == 10
    assert report.in_flight == 0
  end

  test "the shorter timeout applies and the run deadline prevents a later call" do
    {_, report} =
      Budget.with_run([elapsed_ms: 10_000], fn context ->
        assert {:ok, _} =
                 vote(context, fn opts ->
                   assert opts[:total_timeout] == 50
                   success()
                 end)

        Agent.update(context.jido_ai_budget, fn state -> %{state | started_at_ms: state.started_at_ms - 10_000} end)
        assert {:error, {:budget, :elapsed_ms}} = vote(context, &blocked/1)
      end)

    assert report.elapsed_ms >= 10_000
    assert report.model_calls == 1
  end

  test "an escaped handle fails closed, invalid settings fail early, and ordinary calls keep their options" do
    {context, _} = Budget.with_run([model_calls: 2], & &1)
    assert {:error, {:budget, :closed}} = vote(context, &blocked/1)

    for invalid <- [[model_calls: -1], [calls: 1], [elapsed_ms: 0], [model_calls: 1, model_calls: 2]] do
      assert_raise ArgumentError, fn -> Budget.with_run(invalid, fn _ -> flunk("accepted invalid limits") end) end
    end

    assert {:ok, _} =
             vote(%{}, fn opts ->
               assert opts[:max_retries] == 2
               success()
             end)
  end

  defp pending_vote(context) do
    parent = self()

    task =
      Task.async(fn ->
        vote(context, fn opts ->
          assert opts[:max_retries] == 0
          send(parent, {:started, self()})
          assert_receive :finish, 5_000
          success()
        end)
      end)

    pid = task.pid
    assert_receive {:started, ^pid}, 5_000
    task
  end

  defp vote(context, answer \\ fn _ -> success() end) do
    AI.generate_object("offline:vote", "Vote", @vote,
      context: context,
      total_timeout: 50,
      max_retries: 2,
      generate_object: fn _, _, _, opts -> answer.(opts) end
    )
  end

  defp blocked(_), do: flunk("called inference after the last permit")
  defp success(usage \\ @usage), do: {:ok, %{object: %{"vote" => "defer"}, usage: usage}}
end
