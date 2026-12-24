Code.require_file("../../support/scripted_object.ex", __DIR__)
Code.require_file("../support/scripted_inference_client.ex", __DIR__)
Code.require_file("../support/resilient_agent.ex", __DIR__)
Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.ModelResilience.SharedBudgetTest do
  use ExUnit.Case, async: true
  @moduletag :integration
  @moduletag :example

  alias Jido.AI
  alias Jido.Examples.ModelResilience.SharedBudget
  alias Jido.Examples.Support.ScriptedObject
  alias Jido.Joi

  alias Jido.Plugin.{InferenceBudget, InferenceRecording}
  alias Jido.Examples.ModelResilience.ScriptedInferenceClient

  defmodule RecordedReviewer do
    use Jido.AI.Agent,
      name: "recorded_reviewer",
      plugins: [InferenceRecording, InferenceBudget]

    ai do
      reasoning Jido.AI.Reasoning.ReAct do
        model "offline:truncated"

        limits do
          model_calls 3
          retries 1
        end
      end
    end
  end

  test "a recording session alone can replay an ordinary Agent and detects a changed prompt" do
    alias Jido.Examples.ModelResilience.ResilientAgent

    review = fn session, client, input ->
      context = InferenceRecording.bind(%{jido_ai_inference_client: client}, session, "case/ben")
      agent = ResilientAgent.instantiate!(id: "ben")
      signal = ResilientAgent.request_signal!(%{input: input})

      assert {:ok, _, [%Jido.Agent.Directive.Reply{signal: reply}]} =
               ResilientAgent.cmd(agent, signal, context: context)

      reply.data.output
    end

    assert {:ok, answer, tape} = InferenceRecording.record(&review.(&1, ScriptedInferenceClient, "Review"))
    assert answer == "Offline answer from offline:ok"
    assert {:ok, ^answer} = InferenceRecording.replay(tape, &review.(&1, nil, "Review"))
    assert {:error, {:request_mismatch, [:messages]}} = InferenceRecording.replay(tape, &review.(&1, nil, "Changed"))
  end

  test "both Plugins see the first Agent answer and its repair, even in reverse declaration order" do
    assert {:ok, {answer, report}, tape} =
             InferenceRecording.record(&run_review(&1, 2, ScriptedInferenceClient))

    assert %{status: :completed, model_calls: 2, retries: 1} = answer
    assert report.model_calls == 2
    assert report.usage.total_tokens == 24
    assert length(tape["entries"]) == 2

    saved = Jason.decode!(Jason.encode!(tape))
    # An invalid client would fail if replay dispatched a provider call.
    assert {:ok, {^answer, replay}} = InferenceRecording.replay(saved, &run_review(&1, 2, nil))
    assert replay.usage == report.usage
    assert replay.model_calls == 2

    assert {:error, {:unused_entries, 1}} =
             InferenceRecording.replay(saved, fn session ->
               assert {%{status: :blocked}, %{model_calls: 1, stop_reason: :model_calls}} =
                        run_review(session, 1, nil)
             end)
  end

  test "a live AgentServer takes both bindings from each command" do
    instance = __MODULE__.ReviewInstance
    start_supervised!({Jido, name: instance})
    assert {:ok, server} = Jido.start_agent(instance, RecordedReviewer, id: "live-reviewer")
    assert :ok = Jido.AgentServer.await_ready(server)

    assert {:ok, {:completed, %{model_calls: 2}}, %{"entries" => [_, _]}} =
             InferenceRecording.record(fn session ->
               InferenceBudget.with_run([model_calls: 2], fn budget ->
                 context =
                   budget
                   |> InferenceRecording.bind(session, "live")
                   |> Map.put(:jido_ai_inference_client, ScriptedInferenceClient)

                 signal = RecordedReviewer.request_signal!(%{input: "Review"})
                 assert {:ok, %{reply: reply}} = Jido.AgentServer.call(server, signal, context: context)
                 reply.data.status
               end)
             end)

    signal = RecordedReviewer.request_signal!(%{input: "Again"})
    assert {:ok, %{reply: reply}} = Jido.AgentServer.call(server, signal)
    assert %{status: :blocked, model_calls: 0} = reply.data
  end

  defp run_review(session, limit, client) do
    InferenceBudget.with_run([model_calls: limit], fn budget ->
      context = budget |> InferenceRecording.bind(session, "case/ada") |> Map.put(:jido_ai_inference_client, client)
      agent = RecordedReviewer.instantiate!(id: "ada")
      signal = RecordedReviewer.request_signal!(%{input: "Review"})

      assert {:ok, _, [%Jido.Agent.Directive.Reply{signal: reply}]} =
               RecordedReviewer.cmd(agent, signal, context: context)

      Map.take(reply.data, [:status, :model_calls, :retries, :output])
    end)
  end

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

  test "a retry holds the last permit while another participant asks for it" do
    parent = self()
    replies = [{:error, :timeout}, {:ok, %{object: %{"vote" => "defer"}}}]

    {{result, report}, calls} =
      ScriptedObject.run(replies, fn generate ->
        Jido.Plugin.InferenceBudget.with_run([model_calls: 2], fn budget ->
          assert {:error, :timeout} = vote("Ada", budget, generate)

          retry =
            Task.async(fn ->
              vote("Ada", budget, fn model, context, schema, opts ->
                reply = generate.(model, context, schema, opts)
                send(parent, :retry_started)
                assert_receive :finish, 5_000
                reply
              end)
            end)

          assert_receive :retry_started, 5_000
          assert {:error, {:budget, :model_calls}} = vote("Ben", budget, generate)
          send(retry.pid, :finish)
          Task.await(retry)
        end)
      end)

    assert {:ok, %{object: %{vote: "defer"}}} = result
    assert report.stop_reason == :model_calls
    assert report.model_calls == 2
    assert report.model_calls == length(calls)
    assert report.in_flight == 0
    assert report.unmetered_calls == 2
    assert report.unpriced_calls == 2
    assert Enum.all?(calls, &(&1.options[:max_retries] == 0))
    assert [first, second] = calls
    assert first.messages == second.messages
  end

  defp vote(name, budget, generate) do
    {:ok, context} = AI.Context.compose("Vote for #{name}")

    AI.generate_object("offline:panel", context, Joi.object(%{vote: Joi.string()}),
      context: budget,
      generate_object: generate
    )
  end

  test "a stricter request limit prevents repair before the run runs out" do
    request = %{input: "Review", model: "offline:truncated", limits: %{model_calls: 1}}
    assert {{:ok, %{reviews: [review]}}, report} = SharedBudget.run([%{id: "test", request: request}], model_calls: 4)
    assert review.status == :blocked
    assert report.model_calls == 1
    assert report.stop_reason == nil
  end
end
