defmodule Jido.Examples.ApprovalWorkflow.SelectFare do
  @moduledoc "Selects one current fare for later approval."

  alias Jido.Joi

  use Jido.Action,
    name: "examples_flight_booking_select",
    schema:
      Joi.object(%{
        option_id: Joi.string() |> Joi.min(1),
        search_revision: Joi.integer() |> Joi.min(1),
        passenger_ref: Joi.string() |> Joi.min(1)
      })

  alias Jido.Error

  @impl true
  def run(input, %{agent_state: state}) do
    with :ok <- selectable(state),
         :ok <- current_revision(input.search_revision, state.search_revision),
         {:ok, option} <- find_option(state.offered_options, input.option_id) do
      {:ok,
       %{
         state
         | selection: option,
           passenger_ref: input.passenger_ref,
           approval: :pending,
           booking_status: :awaiting_approval
       }}
    end
  end

  defp selectable(%{booking_status: :awaiting_selection}), do: :ok

  defp selectable(_state),
    do: {:error, Error.validation_error("flight is not awaiting selection")}

  defp current_revision(revision, revision), do: :ok

  defp current_revision(_given, _current),
    do: {:error, Error.validation_error("flight search revision is stale")}

  defp find_option(options, id) do
    case Enum.find(options, &(&1.id == id)) do
      nil -> {:error, Error.validation_error("selected fare is not in the current offer set")}
      option -> {:ok, option}
    end
  end
end

defmodule Jido.Examples.ApprovalWorkflow.ApproveBooking do
  @moduledoc false

  alias Jido.Joi

  use Jido.Action,
    name: "examples_flight_booking_approve",
    schema: Jido.Examples.ApprovalWorkflow.Review.schema()

  alias Jido.Error
  alias Jido.Examples.ApprovalWorkflow.{BookingPlugin, Review}

  @impl true
  def run(reviewed, %{agent_id: agent_id, agent_state: state} = context) do
    with {:ok, _adapter} <- booking_adapter(context),
         {:ok, current} <- current_review(state),
         :ok <- same_review(reviewed, current) do
      booking_key = "#{agent_id}:#{current.search_revision}:#{current.option_id}"

      # The request repeats only facts the reviewer saw.
      request = Map.take(current, [:option_id, :fare_revision, :passenger_ref])

      next_state = %{
        state
        | approval: :approved,
          booking_status: :submitting,
          booking_key: booking_key,
          last_error: ""
      }

      {:ok, next_state, [BookingPlugin.submit(request, booking_key)]}
    end
  end

  defp current_review(state) do
    with :error <- Review.from_state(state) do
      {:error, Error.validation_error("flight is not ready for approval")}
    end
  end

  # A person approved one review. A later search or selection replaces it, so
  # an approval that was held or delayed must not submit the newer fare.
  # Other Signal fields, such as a reviewer name, take no part in the comparison.
  defp same_review(reviewed, current) do
    if Map.take(reviewed, Map.keys(current)) == current do
      :ok
    else
      {:error, Error.validation_error("the approval does not match the current selection")}
    end
  end

  defp booking_adapter(context) do
    case Joi.parse(Joi.tuple({Joi.atom(), Joi.any()}), Map.get(context, :booking_adapter)) do
      {:ok, adapter} ->
        {:ok, adapter}

      {:error, _issues} ->
        {:error, Error.validation_error("booking adapter is required in caller context")}
    end
  end
end

defmodule Jido.Examples.ApprovalWorkflow.BookingSucceeded do
  @moduledoc false

  alias Jido.Joi

  use Jido.Action,
    name: "examples_flight_booking_succeeded",
    schema:
      Joi.object(%{
        booking_key: Joi.string() |> Joi.min(1),
        booking_id: Joi.string() |> Joi.min(1)
      })

  @impl true
  def run(%{booking_key: key, booking_id: booking_id}, %{
        agent_state: %{booking_key: key, booking_status: :submitting} = state
      }) do
    {:ok, %{state | booking_status: :booked, booking_id: booking_id, last_error: ""}}
  end

  def run(_input, %{agent_state: state}), do: {:ok, state}
end

defmodule Jido.Examples.ApprovalWorkflow.BookingFailed do
  @moduledoc false

  alias Jido.Joi

  use Jido.Action,
    name: "examples_flight_booking_failed",
    schema: Joi.object(%{booking_key: Joi.string() |> Joi.min(1), reason: Joi.string()})

  @impl true
  def run(%{booking_key: key, reason: reason}, %{
        agent_state: %{booking_key: key, booking_status: :submitting} = state
      }) do
    {:ok, %{state | booking_status: :failed, last_error: reason}}
  end

  def run(_input, %{agent_state: state}), do: {:ok, state}
end

defmodule Jido.Examples.ApprovalWorkflow.Cancel do
  @moduledoc false

  alias Jido.Joi

  use Jido.Action,
    name: "examples_flight_booking_cancel",
    schema: Joi.object(%{})

  alias Jido.Error

  @impl true
  def run(_input, %{agent_state: %{booking_status: status} = state})
      when status in [:awaiting_selection, :awaiting_approval] do
    {:ok, %{state | booking_status: :cancelled, approval: :not_requested}}
  end

  def run(_input, _context) do
    {:error, Error.validation_error("flight can no longer be cancelled")}
  end
end

defmodule Jido.Examples.ApprovalWorkflow.ApproveFlow do
  @moduledoc """
  Composes booking approval without losing its deferred booking request.
  """
  use Jido.Flow,
    name: "examples_flight_booking_approve_flow"

  flow do
    step "approve",
      action: Jido.Examples.ApprovalWorkflow.ApproveBooking,
      params: input()

    output result("approve")
  end
end
