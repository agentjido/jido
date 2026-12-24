Code.require_file("ports.ex", __DIR__)
Code.require_file("support/adapters.ex", __DIR__)
Code.require_file("review.ex", __DIR__)
Code.require_file("booking_actions.ex", __DIR__)
Code.require_file("booking_plugin.ex", __DIR__)
Code.require_file("search_flow.ex", __DIR__)
Code.require_file("approval_workflow.ex", __DIR__)

defmodule Jido.Examples.Applications.ApprovalWorkflowTest do
  use Jido.Test.Agent.WorkflowSDKCase
  @moduletag :integration
  @moduletag :example

  alias Jido.Examples.ApprovalWorkflow, as: Example

  alias Jido.Examples.ApprovalWorkflow.{
    ApproveBooking,
    ApproveFlow,
    FakeBookingAPI,
    FixtureSearch,
    Review,
    SubmitBooking
  }

  @constraints %{origin: "ORD", destination: "LAX", date: "2026-10-01", max_price: 400}
  @offers [
    %{
      id: "fare-1",
      origin: "ORD",
      destination: "LAX",
      date: "2026-10-01",
      price: 300,
      fare_revision: "r1"
    }
  ]

  @changed_offers [
    %{
      id: "fare-1",
      origin: "ORD",
      destination: "LAX",
      date: "2026-10-01",
      price: 350,
      fare_revision: "r2"
    },
    %{
      id: "fare-2",
      origin: "ORD",
      destination: "LAX",
      date: "2026-10-01",
      price: 320,
      fare_revision: "r1"
    }
  ]

  defp search(server, offers \\ @offers) do
    {:ok, route_signal_1} = Example.search_flights_signal(%{constraints: @constraints})

    Jido.AgentServer.call(server, route_signal_1, context: %{search: {FixtureSearch, {:ok, offers}}})
  end

  defp select(server, revision \\ 1, option_id \\ "fare-1") do
    {:ok, route_signal_2} =
      Example.select_fare_signal(%{
        option_id: option_id,
        search_revision: revision,
        passenger_ref: "passenger-ref"
      })

    Jido.AgentServer.call(server, route_signal_2, [])
  end

  # The application shows this map to the reviewer and sends it back unchanged.
  defp review(server) do
    {:ok, review} = Review.from_state(Jido.AgentServer.snapshot(server).agent.state)
    review
  end

  defp approve_signal(review), do: Example.approve_booking_signal!(review)

  defp approve(server, review, api) do
    Jido.AgentServer.call(server, approve_signal(review), context: %{booking_adapter: {FakeBookingAPI, api}})
  end

  # A refused approval commits nothing: the selection stays pending and no request leaves.
  defp assert_refused(server, review, api, message) do
    before = Jido.AgentServer.snapshot(server)

    assert {:ok, %Jido.AgentServer.TurnResult{status: :failed, error: error}} = approve(server, review, api)
    assert Enum.any?(errors(error), &(&1.message == message))
    assert Jido.AgentServer.snapshot(server) == before
    assert %{approval: :pending, booking_status: :awaiting_approval} = before.agent.state
    assert FakeBookingAPI.calls(api) == []
  end

  test "approval returns a portable Directive and live dispatch completes in a later Turn", %{
    jido: jido
  } do
    api = start_supervised!(FakeBookingAPI)
    server = start_agent!(jido, Example)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = search(server)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = select(server)
    selected = Jido.AgentServer.snapshot(server).agent
    context = %{booking_adapter: {FakeBookingAPI, api}}
    review = review(server)

    assert review == %{
             search_revision: 1,
             option_id: "fare-1",
             fare_revision: "r1",
             price: 300,
             passenger_ref: "passenger-ref"
           }

    assert {:ok, candidate, [%SubmitBooking{} = directive]} =
             Example.cmd(selected, approve_signal(review), context: context)

    execution_context = Map.merge(context, %{agent_id: selected.id, agent_state: selected.state})
    direct = Jido.Exec.run(ApproveBooking, review, execution_context)
    assert direct == Jido.Exec.run(ApproveFlow, review, execution_context)
    assert {:ok, _, [^directive]} = direct

    assert Map.keys(Map.from_struct(directive)) |> Enum.sort() == [:idempotency_key, :request]
    assert candidate.state.booking_status == :submitting
    assert FakeBookingAPI.calls(api) == []
    assert Jido.AgentServer.snapshot(server).agent == selected

    (
      assert {:ok, %Jido.AgentServer.TurnResult{} = turn_result} =
               Jido.AgentServer.call(server, approve_signal(review), context: context)

      assert turn_result.status in [:committed, :waiting]
      assert candidate == Jido.AgentServer.snapshot(server).agent
    )

    eventually(fn -> Jido.AgentServer.snapshot(server).agent.state.booking_status == :booked end)

    assert [{key, request}] = FakeBookingAPI.calls(api)
    assert key == candidate.state.booking_key
    assert request == %{option_id: "fare-1", fare_revision: "r1", passenger_ref: "passenger-ref"}
    assert Jido.AgentServer.snapshot(server).agent_revision == 4
  end

  test "a stale selection fails and cancelled work cannot be approved", %{jido: jido} do
    api = start_supervised!(FakeBookingAPI)
    server = start_agent!(jido, Example)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = search(server)

    {:ok, route_signal_3} = Example.update_preferences_signal(%{constraints: @constraints})

    (
      assert {:ok, %Jido.AgentServer.TurnResult{} = turn_result} =
               Jido.AgentServer.call(server, route_signal_3, context: %{search: {FixtureSearch, {:ok, @offers}}})

      assert turn_result.status in [:committed, :waiting]
      refreshed = Jido.AgentServer.snapshot(server).agent
    )

    assert refreshed.state.search_revision == 2
    before = Jido.AgentServer.snapshot(server)

    assert {:ok, %Jido.AgentServer.TurnResult{status: :failed, error: error}} =
             select(server, 1)

    assert Enum.any?(errors(error), &(&1.message == "flight search revision is stale"))
    assert Jido.AgentServer.snapshot(server) == before

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = select(server, 2)
    reviewed = review(server)

    {:ok, route_signal_4} = Example.cancel_signal(%{})

    (
      assert {:ok, %Jido.AgentServer.TurnResult{} = turn_result} =
               Jido.AgentServer.call(server, route_signal_4, [])

      assert turn_result.status in [:committed, :waiting]
      cancelled = Jido.AgentServer.snapshot(server).agent
    )

    assert cancelled.state.booking_status == :cancelled
    before = Jido.AgentServer.snapshot(server)

    assert {:ok, %Jido.AgentServer.TurnResult{status: :failed, error: error}} = approve(server, reviewed, api)
    assert Enum.any?(errors(error), &(&1.message == "flight is not ready for approval"))

    assert Jido.AgentServer.snapshot(server) == before
    assert FakeBookingAPI.calls(api) == []
  end

  test "the current selection is approved once when the same Signal repeats", %{jido: jido} do
    api = start_supervised!(FakeBookingAPI)
    server = start_agent!(jido, Example)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = search(server)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = select(server)
    context = %{booking_adapter: {FakeBookingAPI, api}}
    approval = approve_signal(review(server))

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} =
             Jido.AgentServer.call(server, approval, context: context)

    eventually(fn -> Jido.AgentServer.snapshot(server).agent.state.booking_status == :booked end)

    assert {:ok, %Jido.AgentServer.TurnResult{status: :failed, error: error}} =
             Jido.AgentServer.call(server, approval, context: context)

    assert Enum.any?(errors(error), &(&1.message == "flight is not ready for approval"))
    assert [{_key, %{option_id: "fare-1"}}] = FakeBookingAPI.calls(api)
  end

  test "a delayed approval for an earlier fare leaves the new selection pending", %{jido: jido} do
    api = start_supervised!(FakeBookingAPI)
    server = start_agent!(jido, Example)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = search(server, @changed_offers)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = select(server, 1, "fare-1")
    reviewed_first = review(server)

    # The reviewer still looks at fare-1 while the traveller searches again and picks fare-2.
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = search(server, @changed_offers)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = select(server, 2, "fare-2")
    reselected = Jido.AgentServer.snapshot(server).agent
    assert reselected.state.selection.id == "fare-2"

    assert {:error, _error} =
             Example.cmd(reselected, approve_signal(reviewed_first), context: %{booking_adapter: {FakeBookingAPI, api}})

    assert_refused(server, reviewed_first, api, "the approval does not match the current selection")

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = approve(server, review(server), api)
    eventually(fn -> Jido.AgentServer.snapshot(server).agent.state.booking_status == :booked end)
    assert [{_key, %{option_id: "fare-2", fare_revision: "r1"}}] = FakeBookingAPI.calls(api)
  end

  test "a fare that changed under the same ID needs a new review", %{jido: jido} do
    api = start_supervised!(FakeBookingAPI)
    server = start_agent!(jido, Example)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = search(server)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = select(server)
    reviewed_at_300 = review(server)

    # The next search returns fare-1 again, now at 350 with fare revision r2.
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = search(server, @changed_offers)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = select(server, 2)
    current = review(server)
    assert %{option_id: "fare-1", price: 350, fare_revision: "r2"} = current

    assert_refused(server, reviewed_at_300, api, "the approval does not match the current selection")

    # Each reviewed fact is bound alone. Every other field is current.
    for stale <- [
          %{search_revision: 1},
          %{option_id: "fare-2"},
          %{price: 300},
          %{fare_revision: "r1"},
          %{passenger_ref: "another-passenger"}
        ] do
      assert_refused(server, Map.merge(current, stale), api, "the approval does not match the current selection")
    end

    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = approve(server, current, api)
    eventually(fn -> Jido.AgentServer.snapshot(server).agent.state.booking_status == :booked end)
    assert [{_key, %{option_id: "fare-1", fare_revision: "r2"}}] = FakeBookingAPI.calls(api)
  end

  test "an approval without the complete review is refused", %{jido: jido} do
    api = start_supervised!(FakeBookingAPI)
    server = start_agent!(jido, Example)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = search(server)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = select(server)
    before = Jido.AgentServer.snapshot(server)

    for incomplete <- [%{}, Map.delete(review(server), :price), Map.delete(review(server), :search_revision)] do
      assert {:ok, %Jido.AgentServer.TurnResult{status: :failed}} = approve(server, incomplete, api)
      assert Jido.AgentServer.snapshot(server) == before
    end

    assert %{approval: :pending, booking_status: :awaiting_approval} = before.agent.state
    assert FakeBookingAPI.calls(api) == []
  end

  test "stale result Signals cannot replace a terminal booking", %{jido: jido} do
    api = start_supervised!(FakeBookingAPI)
    server = start_agent!(jido, Example)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = search(server)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = select(server)

    (
      assert {:ok, %Jido.AgentServer.TurnResult{} = turn_result} = approve(server, review(server), api)

      assert turn_result.status in [:committed, :waiting]
      approved = Jido.AgentServer.snapshot(server).agent
    )

    eventually(fn -> Jido.AgentServer.snapshot(server).agent.state.booking_status == :booked end)
    booked = Jido.AgentServer.snapshot(server).agent

    messages = [
      signal("examples.flight.booking_succeeded", %{
        booking_key: "old-search",
        booking_id: "wrong"
      }),
      signal("examples.flight.booking_failed", %{
        booking_key: approved.state.booking_key,
        reason: "late failure"
      })
    ]

    for message <- messages do
      assert(
        {:ok, %Jido.AgentServer.TurnResult{} = turn_result} =
          Jido.AgentServer.call(server, message)
      )

      assert turn_result.status in [:committed, :waiting]
      assert booked == Jido.AgentServer.snapshot(server).agent
    end

    assert length(FakeBookingAPI.calls(api)) == 1
  end

  test "provider failure enters through a separate result Turn", %{jido: jido} do
    api = start_supervised!({FakeBookingAPI, result: :timeout})
    server = start_agent!(jido, Example)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = search(server)
    assert {:ok, %Jido.AgentServer.TurnResult{status: :committed}} = select(server)

    (
      assert {:ok, %Jido.AgentServer.TurnResult{} = turn_result} = approve(server, review(server), api)

      assert turn_result.status in [:committed, :waiting]
      agent = Jido.AgentServer.snapshot(server).agent
    )

    assert agent.state.booking_status == :submitting
    eventually(fn -> Jido.AgentServer.snapshot(server).agent.state.booking_status == :failed end)
    assert Jido.AgentServer.snapshot(server).agent.state.last_error == ":timeout"
    assert length(FakeBookingAPI.calls(api)) == 1
  end
end
