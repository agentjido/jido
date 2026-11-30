defmodule Jido.Examples.ApprovalWorkflow do
  @moduledoc """
  A multi-turn application Agent that searches, selects, approves, and books a flight.

  Reads occur inside the search Flow. Approval commits `:submitting` state and
  returns a booking Directive in a plain effect list. The approval Flow
  preserves that request. The booking Plugin calls the supplied adapter
  after commit and sends one result Signal back to the Agent.
  """

  use Jido.Agent,
    name: "examples_flight_booking",
    description: "Runs a structured flight search and approval process",
    plugins: [Jido.Examples.ApprovalWorkflow.BookingPlugin]

  state do
    schema Zoi.object(
             %{
               trip_constraints: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{}),
               search_revision: Zoi.integer() |> Zoi.min(0) |> Zoi.default(0),
               offered_options: Zoi.list(Zoi.map(unrecognized_keys: :preserve)) |> Zoi.default([]),
               selection: Zoi.map(unrecognized_keys: :preserve) |> Zoi.default(%{}),
               passenger_ref: Zoi.string() |> Zoi.default(""),
               approval: Zoi.enum([:not_requested, :pending, :approved]) |> Zoi.default(:not_requested),
               booking_status:
                 Zoi.enum([
                   :idle,
                   :awaiting_selection,
                   :awaiting_approval,
                   :submitting,
                   :booked,
                   :failed,
                   :cancelled
                 ])
                 |> Zoi.default(:idle),
               booking_key: Zoi.string() |> Zoi.default(""),
               booking_id: Zoi.string() |> Zoi.default(""),
               last_error: Zoi.string() |> Zoi.default("")
             },
             unrecognized_keys: :preserve
           )
  end

  routes do
    signal_source "/examples/flight_booking"

    route "examples.flight.request", Jido.Examples.ApprovalWorkflow.SearchFlow, as: :search_flights do
    end

    route "examples.flight.preferences_updated", Jido.Examples.ApprovalWorkflow.SearchFlow, as: :update_preferences do
    end

    route "examples.flight.select", Jido.Examples.ApprovalWorkflow.SelectFare, as: :select_fare

    route "examples.flight.approve", Jido.Examples.ApprovalWorkflow.ApproveFlow, as: :approve_booking do
    end

    route "examples.flight.cancel", Jido.Examples.ApprovalWorkflow.Cancel, as: :cancel

    route "examples.flight.booking_succeeded", Jido.Examples.ApprovalWorkflow.BookingSucceeded

    route "examples.flight.booking_failed", Jido.Examples.ApprovalWorkflow.BookingFailed
  end
end
