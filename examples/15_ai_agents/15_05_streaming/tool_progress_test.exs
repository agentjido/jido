Code.require_file("tool_progress.ex", __DIR__)

defmodule Jido.Examples.AI.Streaming.ToolProgressTest do
  use Jido.Test.Case, async: false
  import Mimic
  alias Jido.Examples.AI.Streaming.{Progress, Reader}
  alias Jido.Test.Examples.AIModel

  @moduletag :integration
  @moduletag :example
  setup :set_mimic_global
  setup :verify_on_exit!

  test "overlapping requests isolate the same call IDs and restart stream sequences", %{jido: instance} do
    owner = self()

    expect(ReqLLM, :stream_text, 4, fn model, context, _options ->
      tools = Enum.filter(context.messages, &(&1.role == :tool))

      response =
        case tools do
          [] ->
            send(owner, {:waiting, self()})
            assert_receive :continue, 5_000

            calls =
              for {id, key} <- [{"a", "public"}, {"b", "private"}, {"c", "missing"}] do
                ReqLLM.ToolCall.new(id, "read_item", Jason.encode!(%{key: key}))
              end

            AIModel.tool_response(model, context, calls)

          results ->
            assert Enum.map(results, & &1.tool_call_id) == ["a", "b", "c"]
            assert inspect(hd(results).content) =~ "item text"
            AIModel.text_response(model, context, "Summary")
        end

      {:ok, ReqLLM.Cache.stream_response(response, ReqLLM.model!(model), context)}
    end)

    requests = for _ <- 1..2, do: start_request(instance)
    assert_receive {:waiting, first}, 5_000
    assert_receive {:waiting, second}, 5_000
    assert Enum.all?(requests, fn {_, id, _} -> attached?(id) end)
    send(first, :continue)
    send(second, :continue)

    for {_server, id, task} <- requests do
      assert {{:ok, %{status: :committed, reply: reply}}, events} = Task.await(task, 10_000)
      assert reply.data.output == "Summary"
      assert reply.data.model_calls == 2
      assert Enum.all?(events, &(&1.request_id == id))

      assert Enum.all?(events, fn event ->
               Map.drop(event, [:event, :request_id, :stream_id, :sequence, :call_id]) == %{}
             end)

      streams = events |> Enum.filter(&Map.has_key?(&1, :sequence)) |> Enum.group_by(& &1.stream_id)
      assert map_size(streams) == 2

      for {_stream_id, stream} <- streams do
        assert Enum.map(stream, & &1.sequence) == Enum.to_list(0..(length(stream) - 1))
      end

      assert phases(events, "a") == [:proposed, :started, :finished]
      assert phases(events, "b") == [:proposed, :refused]
      assert phases(events, "c") == [:proposed, :started, :failed]
      refute attached?(id)
    end
  end

  test "cancelling the active Turn removes its handler", %{jido: instance} do
    owner = self()

    expect(ReqLLM, :stream_text, fn _, _, _ ->
      send(owner, {:waiting, self()})
      assert_receive :unexpected, 5_000
    end)

    {server, id, task} = start_request(instance)
    assert_receive {:waiting, worker}, 5_000
    assert attached?(id)
    assert :ok = Jido.AgentServer.cancel_turn(server, id)
    assert {{:ok, %{status: :cancelled}}, [%{event: :stream, sequence: 0}]} = Task.await(task)
    refute attached?(id)
    refute Process.alive?(worker)
  end

  defp start_request(instance) do
    {:ok, server} = Jido.start_agent(instance, Reader.instantiate!(id: unique_id("reader")))
    :ok = Jido.AgentServer.await_ready(server)
    request = Reader.request_signal!(%{input: "Read three items", stream: true})

    task =
      Task.async(fn ->
        result = Progress.run(server, request, self())
        {result, collect([])}
      end)

    {server, request.id, task}
  end

  defp collect(events) do
    receive do
      {:progress, event} -> collect([event | events])
    after
      0 -> Enum.reverse(events)
    end
  end

  defp phases(events, id), do: for(%{call_id: ^id, event: phase} <- events, do: phase)

  defp attached?(id) do
    Enum.any?(:telemetry.list_handlers([:jido, :ai, :tool, :result]), &(&1.id == {Progress, id}))
  end
end
