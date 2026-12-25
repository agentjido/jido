Code.require_file("../../support/scripted_object.ex", __DIR__)
Code.require_file("example.ex", __DIR__)

defmodule Jido.Examples.ReleaseReview.ReplayTest do
  use ExUnit.Case, async: true
  @moduletag :integration
  @moduletag :example

  alias Jido.Plugin.InferenceRecording, as: Recording
  alias Jido.Examples.ReleaseReview.LocalVote
  alias Jido.Examples.Support.ScriptedObject

  @task "Private release notes"
  @answer {:ok, %{object: %{"vote" => "undecided"}, usage: %{input_tokens: 4, output_tokens: 2}}}

  setup do
    Mimic.stub(ReqLLM)
    :ok
  end

  test "a timeout and a valid vote replay with the same Action error, retry policy and usage" do
    {{:ok, results, tape}, calls} =
      ScriptedObject.run([{:error, :timeout}, @answer], fn generate ->
        Recording.record(&two_votes(&1, generate))
      end)

    assert [first, second] = calls
    assert first == second
    assert [{:error, :timeout, false}, {:ok, %{vote: "undecided", usage: %{total_tokens: 6}}}] = results

    assert {{:ok, ^results}, []} =
             ScriptedObject.run([], fn generate ->
               Recording.replay(tape, &two_votes(&1, generate))
             end)
  end

  test "a changed prompt or schema and a call after the last entry fail without a provider" do
    {{:ok, {:ok, vote}, tape}, [_]} =
      ScriptedObject.run([@answer], fn generate ->
        Recording.record(&review(&1, generate, "first", @task))
      end)

    assert vote.vote == "undecided"

    ScriptedObject.run([], fn generate ->
      prompt = "Other private notes"

      assert {:error, {:request_mismatch, [:messages]}} =
               Recording.replay(tape, fn session ->
                 assert {:error, %Jido.Error.ExecutionError{}} = review(session, generate, "first", prompt)
               end)

      assert {:error, {:request_mismatch, [:schema]}} =
               Recording.replay(tape, fn session ->
                 # The same answer also fits a less restrictive schema.
                 assert {:error, {:request_mismatch, [:schema]}} =
                          Jido.AI.generate_object("offline:review", @task, Jido.Joi.object(%{vote: Jido.Joi.string()}),
                            max_retries: 0,
                            generate_object: generate,
                            recording: {session, "first"}
                          )
               end)

      assert {:error, :missing_entry} =
               Recording.replay(tape, fn session ->
                 assert {:ok, ^vote} = review(session, generate, "first", @task)
                 assert {:error, %Jido.Error.ExecutionError{}} = review(session, generate, "extra", @task)
               end)
    end)
  end

  defp two_votes(session, generate) do
    for key <- ["first", "second"] do
      case review(session, generate, key, @task) do
        {:error, %Jido.Error.ExecutionError{details: %{reason: reason}} = error} ->
          {:error, reason, Jido.Error.retryable?(error)}

        {:ok, vote} ->
          {:ok, vote}
      end
    end
  end

  defp review(session, generate, key, task) do
    config = LocalVote.offline(generate)
    LocalVote.review(task, Recording.bind(config, session, key))
  end
end
