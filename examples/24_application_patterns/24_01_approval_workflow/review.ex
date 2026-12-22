defmodule Jido.Examples.ApprovalWorkflow.Review do
  @moduledoc """
  The facts one person approves: one fare at one search revision for one passenger.

  The application shows `from_state/1` to the reviewer and sends the same map
  back as the approval Signal data. `ApproveBooking` in `booking_actions.ex`
  builds the review again from committed state and accepts the approval only
  when the two are equal.
  """

  alias Jido.Joi

  @schema Joi.object(%{
            search_revision: Joi.integer() |> Joi.min(1),
            option_id: Joi.string() |> Joi.min(1),
            fare_revision: Joi.string() |> Joi.min(1),
            price: Joi.number(),
            passenger_ref: Joi.string() |> Joi.min(1)
          })

  @doc "Returns the approval Signal schema. Every field is required."
  def schema, do: @schema

  @doc "Builds the review for the selection that awaits approval."
  @spec from_state(map()) :: {:ok, map()} | :error
  def from_state(%{
        booking_status: :awaiting_approval,
        search_revision: search_revision,
        selection: %{id: option_id, fare_revision: fare_revision, price: price},
        passenger_ref: passenger_ref
      })
      when passenger_ref != "" do
    {:ok,
     %{
       search_revision: search_revision,
       option_id: option_id,
       fare_revision: fare_revision,
       price: price,
       passenger_ref: passenger_ref
     }}
  end

  def from_state(_state), do: :error
end
