defmodule Jido.Plugin.Membership do
  @moduledoc """
  Tracks one Agent's expected senders across numbered rounds.

  Configure two distinct Signal types on the Agent.

      plugins: [{Jido.Plugin.Membership,
                 %{share_type: "job.open", receipt_type: "worker.reply"}}]

  Set `:membership` in the initial Agent state.

      %{membership: %{swarm_id: "build", expected: MapSet.new(["a", "b"])}}

  A share starts a round with `%{swarm_id: "build", round: 1}`. A receipt
  also carries `from: "a"`. Use atom keys. The first round is 1. Each
  expected sender can contribute once. The next round can start when all
  senders have contributed. Other Signal types pass through unchanged.

  Supply `schedule` as a list of sender sets to limit the number of rounds
  and vary the senders. The schedule takes precedence over `expected`.
  An empty set completes its round on share. Only successful Turns count.
  `sent` counts shares and `received` counts receipts across all rounds.

  The application supplies routes, validates payloads and authenticates
  senders. This Plugin checks the claimed ID locally. It does not deliver
  Signals or synchronize different Agents.
  """

  use Jido.Plugin, id: "jido.membership", option_keys: [agent: [:share_type, :receipt_type]]

  alias Jido.Joi

  @impl true
  def state_spec(opts) do
    share = opts[:share_type]
    receipt = opts[:receipt_type]

    if valid_id?(share) and valid_id?(receipt) and share != receipt do
      {:membership, schema()}
    else
      {:error, "Membership requires distinct nonblank share_type and receipt_type strings"}
    end
  end

  defp schema do
    count = Joi.integer() |> Joi.min(0) |> Joi.default(0)
    id = Joi.string() |> Joi.refine({__MODULE__, :check_id, []})
    senders = Joi.map_set(id)

    Joi.object(
      %{
        swarm_id: id,
        expected: Joi.optional(senders),
        schedule: Joi.optional(Joi.list(senders)),
        received_from: Joi.default(senders, MapSet.new()),
        sent: count,
        received: count
      },
      unrecognized_keys: :error
    )
    |> Joi.refine({__MODULE__, :check_assignment, []})
  end

  @doc false
  def check_id(id, _opts) do
    if valid_id?(id), do: :ok, else: {:error, "Expected a nonblank ID"}
  end

  defp valid_id?(id), do: is_binary(id) and String.trim(id) != ""

  @doc false
  def check_assignment(state, _opts) do
    if valid_assignment?(state),
      do: :ok,
      else: {:error, "Membership requires an assignment consistent with the round and receipts"}
  end

  defp valid_assignment?(%{sent: 0} = state) do
    (Map.has_key?(state, :expected) or Map.has_key?(state, :schedule)) and
      state.received == 0 and MapSet.size(state.received_from) == 0
  end

  defp valid_assignment?(%{expected: expected, received_from: seen} = state) do
    MapSet.subset?(seen, expected) and valid_prior_count?(state, state.received - MapSet.size(seen))
  end

  defp valid_assignment?(_state), do: false

  defp valid_prior_count?(%{schedule: schedule, sent: round, expected: expected}, count) do
    {prior, remaining} = Enum.split(schedule, round - 1)
    match?([^expected | _], remaining) and Enum.reduce(prior, 0, &(MapSet.size(&1) + &2)) == count
  end

  defp valid_prior_count?(state, count), do: (state.sent - 1) * MapSet.size(state.expected) == count

  @doc "Returns true if the specified round is current and all expected receipts have committed."
  @spec complete?(map(), non_neg_integer()) :: boolean()
  def complete?(%{sent: round, expected: %MapSet{} = expected, received_from: %MapSet{} = seen}, round)
      when is_integer(round) and round > 0,
      do: MapSet.equal?(expected, seen)

  def complete?(_, _), do: false

  @impl true
  def prepare(%{signal: %{type: type, data: data}, plugin_state: state}, opts) do
    cond do
      type == opts[:share_type] -> check_signal(:share, data, state)
      type == opts[:receipt_type] -> check_signal(:receipt, data, state)
      true -> {:ok, :unchanged}
    end
  end

  defp check_signal(operation, %{swarm_id: id} = data, state) do
    round = Map.get(data, :round)

    cond do
      not valid_id?(id) -> {:error, :invalid_swarm_id}
      id != state.swarm_id -> {:error, :wrong_swarm}
      not is_integer(round) or round < 1 -> {:error, :invalid_round}
      round < state.sent -> {:error, :stale_round}
      round > state.sent + 1 -> {:error, :skipped_round}
      operation == :share -> share(state, round)
      true -> receipt(state, round, Map.get(data, :from))
    end
  end

  defp check_signal(_, _, _), do: {:error, :invalid_swarm_id}

  defp share(%{sent: round}, round), do: {:error, :duplicate_round}

  defp share(state, round) do
    if state.sent == 0 or complete?(state, state.sent) do
      assignment(state, round)
    else
      {:error, :awaiting_receipts}
    end
  end

  defp assignment(%{schedule: schedule}, round) do
    case Enum.fetch(schedule, round - 1) do
      {:ok, expected} -> {:ok, {:sent, expected}}
      :error -> {:error, :schedule_complete}
    end
  end

  defp assignment(%{expected: expected}, _round), do: {:ok, {:sent, expected}}

  defp receipt(state, round, from) do
    cond do
      round > state.sent -> {:error, :share_required}
      not MapSet.member?(state.expected, from) -> {:error, :unexpected_sender}
      MapSet.member?(state.received_from, from) -> {:error, :duplicate_sender}
      true -> {:ok, {:received, from}}
    end
  end

  @impl true
  def reduce(%{plugin_state: state, prepared_input: :unchanged}, _opts), do: {:ok, state}

  def reduce(%{plugin_state: state, prepared_input: {:sent, expected}}, _opts) do
    {:ok, Map.merge(state, %{sent: state.sent + 1, expected: expected, received_from: MapSet.new()})}
  end

  def reduce(%{plugin_state: state, prepared_input: {:received, from}}, _opts) do
    {:ok, %{state | received: state.received + 1, received_from: MapSet.put(state.received_from, from)}}
  end
end
