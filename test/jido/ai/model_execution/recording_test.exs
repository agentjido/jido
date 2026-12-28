defmodule Jido.AI.ModelExecution.RecordingTest do
  use Covenant.Case, component: "jido.ai.structured_calls", async: true
  @moduletag obligation: "jido.ai.structured_calls.I4"

  alias Jido.AI
  alias Jido.Joi
  alias Jido.Plugin.InferenceRecording, as: Recording

  @schema Joi.object(%{vote: Joi.enum(["yes", "defer"])})
  @prompt "Check the private canary before the ballot."
  @model "offline:private-model"
  @key "private-juror-id"

  test "replay after a JSON round trip still runs context, strict parsing and usage accounting" do
    {result, recording} = record_vote()
    encoded = Jason.encode!(recording)
    for secret <- [@prompt, @model, @key, "provider-secret"], do: refute(encoded =~ secret)
    assert {:ok, ^result} = Recording.replay(Jason.decode!(encoded), &vote(&1, @key))

    [entry] = recording["entries"]
    corrupt = put_in(entry, ["response", "object", "vote"], "unknown")

    assert {:ok, {:error, {:invalid_object, _}}} =
             Recording.replay(%{recording | "entries" => [corrupt]}, &vote(&1, @key))
  end

  test "a provider that did not report usage stays unmetered" do
    {:ok, original, tape} =
      Recording.record(fn session ->
        vote(session, @key, fn _, _, _, _ -> {:ok, %{object: %{"vote" => "defer"}}} end)
      end)

    assert {:ok, ^original} = Recording.replay(tape, &vote(&1, @key))

    # Some adapters return normalized zeroes even when they never saw an input count.
    for usage <- [
          %{
            input_tokens: 0,
            output_tokens: 3,
            usage_reported: %{"provider-secret" => true, input: false, output: true}
          },
          %{prompt_tokens: 7, completion_tokens: 2, input_includes_cached: false, billing_usage_complete: false}
        ] do
      assert {:ok, _} = round_trip_usage(usage, "defer")
    end
  end

  test "offline object replay does not need a configured client" do
    {answer, tape} = record_vote()

    assert {:ok, ^answer} =
             Recording.replay(tape, fn session ->
               AI.generate_object(@model, @prompt, @schema,
                 context: %{jido_ai_inference_client: nil},
                 recording: {session, @key},
                 temperature: 0
               )
             end)
  end

  test "an unbound call cannot replay a legacy text fixture with unknown account provenance" do
    alias Jido.AI.Context.Identity

    request = %{model: @model, context: ReqLLM.Context.new([ReqLLM.Context.user(@prompt)]), options: []}

    attempt = fn session ->
      AI.InferenceAttempt.call(Recording.bind(%{}, session, @key), {:text, 1}, request, fn _ -> {:error, :timeout} end)
    end

    {:ok, _, %{"entries" => [entry]} = tape} = Recording.record(attempt)
    old_digest = request |> Identity.request() |> Map.fetch!(:options) |> Identity.term_digest()
    legacy = put_in(entry, ["request", "options"], old_digest)
    assert {:error, {:request_mismatch, [:options]}} = Recording.replay(%{tape | "entries" => [legacy]}, attempt)
  end

  test "cache hits, writes and tool counts survive a JSON round trip" do
    for usage <- [
          %{
            input_tokens: 10,
            output_tokens: 2,
            cached_tokens: 80,
            cache_read_input_tokens: 80,
            cache_creation_input_tokens: 9,
            cache_creation: %{ephemeral_5m_input_tokens: 9}
          },
          %{
            prompt_tokens: 100,
            completion_tokens: 7,
            prompt_tokens_details: %{cached_tokens: 85, cache_write_tokens: 3, debug: "provider-secret"},
            completion_tokens_details: %{reasoning_tokens: 1},
            server_tool_use: %{web_search_requests: 3}
          },
          %{
            input_tokens: 20,
            output_tokens: 2,
            cache_read_tokens: 5,
            tool_usage: %{web_search: %{count: 2, unit: :call}}
          },
          %{
            input_tokens: 50,
            output_tokens: 1,
            cache_read_tokens: 10,
            cache_write_tokens: 4,
            cache_write_tokens_by_ttl: %{"5m" => 4},
            tool_usage: %{"search" => %{"count" => 2, "unit" => "call"}}
          }
        ] do
      assert {:ok, %{usage: %{cache_read_tokens: count}}} = round_trip_usage(usage, "yes")
      assert count > 0
    end
  end

  test "replay charges the same token totals for provider aliases and integer strings" do
    for usage <- [
          %{"prompt_tokens" => "5", "completion_tokens" => "3"},
          %{"promptTokenCount" => "5", "candidatesTokenCount" => 3},
          %{promptTokenCount: 6, candidatesTokenCount: 2, totalTokenCount: 8},
          %{input_tokens: 3, output_tokens: 2, toolUsePromptTokenCount: 3},
          %{totalTokenCount: "8"}
        ] do
      assert {:ok, _} = replay_with_budget(%{"vote" => "yes"}, usage)
    end
  end

  test "a malformed reply still consumes its reported usage on replay" do
    for object <- [%{private: self()}, "private response"] do
      assert {:error, :invalid_object_response} = replay_with_budget(object, %{total_tokens: 8})
    end
  end

  defp replay_with_budget(object, usage) do
    run = fn session, generate ->
      {answer, report} =
        Jido.Plugin.InferenceBudget.with_run([total_tokens: 8], fn context ->
          context = Recording.bind(context, session, @key)
          result = AI.generate_object(@model, @prompt, @schema, context: context, generate_object: generate)

          assert {:error, {:budget, :total_tokens}} =
                   AI.generate_object(@model, @prompt, @schema, context: context, generate_object: &never/4)

          result
        end)

      assert report.usage.total_tokens == 8
      answer
    end

    operation = fn _, _, _, _ -> {:ok, %{object: object, usage: usage}} end
    assert {:ok, answer, tape} = Recording.record(&run.(&1, operation))
    json = Jason.encode!(tape)
    refute json =~ "private"
    assert {:ok, ^answer} = Recording.replay(Jason.decode!(json), fn session -> run.(session, &never/4) end)
    answer
  end

  test "malformed or ambiguous token counts cannot silently change during recording" do
    for usage <- [
          %{input_tokens: 3, output_tokens: 2, tool_use_input_tokens: "private invalid count"},
          %{"input_tokens" => 0, input_tokens: 3, output_tokens: 2},
          %{usage_reported: %{"input" => false, input: true}},
          %{cache_write_tokens_by_ttl: %{"short" => 1, short: 3}},
          %{tool_usage: %{"search" => %{count: 1}, search: %{count: 2}}},
          %{tool_usage: %{<<255>> => %{count: 2}}}
        ] do
      generate = fn _, _, _, _ -> {:ok, %{object: %{"vote" => "yes"}, usage: usage}} end
      assert {:error, :unsupported_recording} = Recording.record(&vote(&1, @key, generate))
    end
  end

  test "changing only the prompt, model, options or schema fails without leaking the changed value" do
    {_, recording} = record_vote()

    for {field, override} <- [
          messages: [prompt: "Different private canary, same vote."],
          model: [model: "offline:other"],
          schema: [schema: Joi.object(%{vote: Joi.string()})],
          options: [temperature: 0.8]
        ] do
      assert {:error, {:request_mismatch, [^field]}} =
               error =
               Recording.replay(recording, fn session -> vote(session, @key, &never/4, override) end)

      refute inspect(error) =~ "canary"
      refute inspect(error) =~ @key
    end
  end

  test "overlapping calls can finish and replay in the opposite order" do
    {:ok, results, recording} =
      Recording.record(fn session ->
        slow = pending_vote(session, "a")
        fast = vote(session, "b", fn _, _, _, _ -> {:error, :timeout} end)
        send(slow.pid, :continue)
        [Task.await(slow), fast]
      end)

    assert [{:ok, _}, {:error, :timeout}] = results

    assert {:ok, ^results} = Recording.replay(recording, fn session -> [vote(session, "a"), vote(session, "b")] end)
    assert {:error, {:unused_entries, 1}} = Recording.replay(recording, &vote(&1, "b"))
  end

  test "an interrupted or duplicate call cannot leave a usable recording" do
    assert {:error, :unfinished_recording} =
             Recording.record(fn session -> Task.shutdown(pending_vote(session, @key), :brutal_kill) end)

    assert {:error, :duplicate_entry} =
             Recording.record(fn session ->
               first = pending_vote(session, @key)
               assert {:error, :duplicate_entry} = vote(session, @key)
               send(first.pid, :continue)
               assert {:ok, _} = Task.await(first)
             end)
  end

  test "missing, unused and duplicate IDs fail even if a caller ignores the result" do
    {_, tape} = record_vote()
    assert {:error, :missing_entry} = Recording.replay(tape, &vote(&1, "absent"))
    assert {:error, {:unused_entries, 1}} = Recording.replay(tape, fn _ -> :ok end)

    assert {:error, :duplicate_entry} =
             Recording.replay(tape, fn session ->
               vote(session, @key)
               vote(session, @key)
               :ignored
             end)

    assert {:error, :duplicate_entry} =
             Recording.record(fn session ->
               vote(session, @key, &answer/4)
               vote(session, @key)
             end)

    duplicate = Map.update!(tape, "entries", &(&1 ++ &1))
    assert {:error, :duplicate_entry} = Recording.replay(duplicate, fn _ -> flunk("invalid recording") end)

    [entry] = tape["entries"]

    for bad <- [[entry | :invalid], [%{entry | "request" => %URI{}}], [put_in(entry, ["response", "usage"], %URI{})]] do
      assert {:error, :invalid_recording} =
               Recording.replay(%{tape | "entries" => bad}, fn _ -> flunk("invalid recording") end)
    end
  end

  test "unknown provider failures have a safe offline representation and a closed session cannot go live" do
    {:ok, handle, tape} =
      Recording.record(fn session ->
        vote(session, @key, fn _, _, _, _ -> {:error, %{body: "provider-secret"}} end)
        session
      end)

    refute Jason.encode!(tape) =~ "provider-secret"
    assert {:ok, {:error, :provider_error}} = Recording.replay(tape, &vote(&1, @key))
    assert {:error, :recording_closed} = vote(handle, @key)
    assert {:error, :invalid_recording} = Recording.replay(%{}, fn _ -> :ok end)
  end

  test "the Plugin rejects an ambiguous binding and a stream without contacting a provider" do
    assert {:error, :unsupported_recording} =
             Recording.record(fn session ->
               context = Recording.bind(%{}, session, "agent")

               assert {:error, :duplicate_recording} =
                        AI.generate_object(@model, @prompt, @schema,
                          context: context,
                          recording: {session, "second"},
                          generate_object: &never/4
                        )

               Jido.AI.InferenceAttempt.call(context, {:stream, 1}, %{options: []}, fn _ -> flunk("live stream") end)
             end)
  end

  defp record_vote do
    assert {:ok, result, tape} = Recording.record(fn session -> vote(session, @key, &answer/4) end)
    assert {:ok, %{object: %{vote: "yes"}, usage: %{total_tokens: 5}}} = result
    {result, tape}
  end

  defp vote(session, id, operation \\ &never/4, opts \\ []) do
    AI.generate_object(opts[:model] || @model, opts[:prompt] || @prompt, opts[:schema] || @schema,
      recording: {session, id},
      temperature: opts[:temperature] || 0,
      generate_object: operation
    )
  end

  defp pending_vote(session, id) do
    parent = self()

    operation = fn model, messages, schema, options ->
      send(parent, {:started, self()})
      assert_receive :continue, 5_000
      answer(model, messages, schema, options)
    end

    task = Task.async(fn -> vote(session, id, operation) end)
    pid = task.pid
    assert_receive {:started, ^pid}, 5_000
    task
  end

  defp round_trip_usage(usage, verdict) do
    client = fn _, _, _, _ -> {:ok, %{object: %{"vote" => verdict}, usage: usage}} end
    assert {:ok, result, tape} = Recording.record(&vote(&1, @key, client))
    encoded = Jason.encode!(tape)
    refute encoded =~ "provider-secret"
    assert {:ok, ^result} = Recording.replay(Jason.decode!(encoded), &vote(&1, @key))
    result
  end

  defp never(_, _, _, _), do: flunk("replay reached the provider")

  defp answer(@model, %ReqLLM.Context{}, schema, options) do
    refute Keyword.has_key?(options, :recording)
    assert schema["required"] == ["vote"]
    {:ok, %{object: %{"vote" => "yes"}, usage: %{total_tokens: 5}, private: "provider-secret"}}
  end
end
