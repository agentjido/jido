defmodule Jido.Flow.BuilderWaitsTest do
  use ExUnit.Case, async: false
  @moduletag capture_log: true
  @moduletag :integration
  alias Jido.Durable
  alias Jido.Flow.Builder, as: Flow
  alias Jido.Test.Action.Fixtures.Actions.EchoParamsAction, as: Echo

  @host __MODULE__.Host

  setup do
    start_host()
    :ok
  end

  defp start_host do
    store = {Jido.Persistence.ETS, table: __MODULE__.Store}
    child = {Jido, name: @host, namespace: "builder", persistence: store}
    start_supervised!(child, id: @host)
  end

  defp signal(type, id), do: Jido.Signal.new!(type, %{id: id}, source: "/test")

  defp open(flow) do
    assert {:ok, %{state: :waiting, ref: ref, waits: [wait]}} =
             Durable.start(@host, flow, signal("review.start", 7), now: 100)

    {ref, wait.id}
  end

  test "selection needs a durable host and can finish by signal or by timeout" do
    flow =
      Flow.new("review")
      |> Flow.selection(:run,
        options: [
          %{kind: :await, name: :approved, event: "review.done", match: %{id: Jido.Flow.Ref.input(:id)}},
          %{kind: :timer, name: :expired, after_ms: 50}
        ]
      )
      |> Flow.build!()

    assert {:error, %{details: %{reason: :unsupported_host, capability: :waits}}} = Jido.Exec.run(flow, %{id: 7})
    {ref, id} = open(flow)
    assert {:error, _} = Durable.signal(@host, ref, id, signal("review.done", 8), now: 110)

    assert {:ok, %{state: :completed}} =
             Durable.signal(@host, ref, id, signal("review.done", 7), now: 125)

    assert {:ok, %{selected: "approved", accepted_at: 125, value: %{id: 7}}} =
             Durable.result(@host, ref)

    {ref, _} = open(flow)
    assert {:ok, %{state: :completed}} = Durable.resume(@host, ref, now: 170)

    assert {:ok, %{selected: "expired", accepted_at: 150, value: %{fired_at: 150}}} =
             Durable.result(@host, ref)
  end

  test "waits follow the pipe unless explicitly made independent" do
    base = Flow.new("deadlines") |> Flow.timer(:first, after_ms: 20)
    serial = base |> Flow.timer(:second, after_ms: 30) |> Flow.build!()
    {ref, _} = open(serial)
    assert {:ok, %{state: :waiting, next_wake_at: 150}} = Durable.resume(@host, ref, now: 120)
    assert {:ok, %{state: :completed}} = Durable.resume(@host, ref, now: 150)

    both = base |> Flow.timer(:second, after_ms: 30, needs: []) |> Flow.build!()

    assert {:ok, %{waits: [_, _], ref: ref}} =
             Durable.start(@host, both, signal("review.start", 1), now: 100)

    assert {:ok, %{state: :completed}} = Durable.resume(@host, ref, now: 130)
  end

  test "a review resumes after an instance restart and feeds the next Action" do
    flow =
      Flow.new("review_request")
      |> Flow.step(:request, Echo)
      |> Flow.await(:review,
        event: "review.done",
        match: %{id: Jido.Flow.Ref.result(:request, :id)}
      )
      |> Flow.step(:record, Echo)
      |> Flow.output(%{
        before: Jido.Flow.Ref.result(:request),
        after: Jido.Flow.Ref.result(:record)
      })
      |> Flow.build!()

    {ref, id} = open(flow)
    stop_supervised!(@host)
    start_host()
    assert {:ok, %{state: :waiting, waits: [%{id: ^id}]}} = Durable.resume(@host, ref, now: 110)
    approved = Jido.Signal.new!("review.done", %{id: 7, ok: true}, source: "/test")
    assert {:ok, %{state: :completed}} = Durable.signal(@host, ref, id, approved, now: 111)
    assert {:ok, %{before: %{id: 7}, after: %{id: 7, ok: true}}} = Durable.result(@host, ref)
  end
end
